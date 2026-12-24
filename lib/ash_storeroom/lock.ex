defmodule AshStoreroom.Lock do
  @moduledoc false
  # Shopify ends a store's other keys on every sign-in and renewal, so two at
  # once would leave the app with dead keys. Both run under this lock. It is a
  # Postgres advisory lock on the store's address, so it works before the
  # store has a row, and it ends with the transaction.

  alias AshPostgres.DataLayer.Info
  alias AshStoreroom.{App, Error}

  # The holder makes one call to Shopify, which ends within 10 seconds.
  @max_wait 12_000
  @step 50
  @transaction_timeout 30_000

  @doc """
  Runs `fun` in a transaction, alone for this app and store.

  `fun` returns `{:done, result}` to keep its writes, whatever the result is,
  or `{:error, error}` to undo them. A call inside a call for the same store
  goes straight through.
  """
  def run(app, shop, fun) do
    resource = App.store!(app)
    repo = Info.repo(resource, :mutate)

    lock = %{
      resource: resource,
      repo: repo,
      key: key(app, shop),
      in_caller?: repo.in_transaction?()
    }

    case attempt(lock, fun, now() + @max_wait) do
      :taken -> {:error, %Error{reason: :busy, shop: shop}}
      result -> result
    end
  end

  # Between two tries this holds no database connection, so many processes
  # waiting for one store leave the others their connections. Inside the
  # caller's own transaction there is no way to let go of it.
  defp attempt(lock, fun, deadline) do
    lock.resource
    |> Ash.transact(fn -> locked(lock, fun, deadline) end, timeout: @transaction_timeout)
    |> case do
      {:ok, {:done, result}} ->
        result

      {:ok, :taken} ->
        if lock.in_caller? or now() >= deadline do
          :taken
        else
          Process.sleep(@step)
          attempt(lock, fun, deadline)
        end

      # The shape differs with the app's Ash settings; callers get one.
      {:error, error} ->
        {:error, Ash.Error.to_error_class(error)}
    end
  end

  defp locked(lock, fun, deadline) do
    if acquire(lock, deadline), do: fun.(), else: :taken
  end

  # Asks again and again. A lock that waits inside Postgres needs a timeout,
  # and that timeout would end the caller's own transaction too.
  defp acquire(lock, deadline) do
    %{rows: [[acquired?]]} = lock.repo.query!("SELECT pg_try_advisory_xact_lock($1)", [lock.key])

    if acquired? or not lock.in_caller? or now() >= deadline do
      acquired?
    else
      Process.sleep(@step)
      acquire(lock, deadline)
    end
  end

  defp key(app, shop) do
    <<key::signed-64, _rest::binary>> = :crypto.hash(:sha256, "ash_storeroom:#{app}:#{shop}")
    key
  end

  defp now, do: System.monotonic_time(:millisecond)
end
