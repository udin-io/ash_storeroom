defmodule AshStoreroom.Store.Changes.Helpers do
  @moduledoc false

  alias Ash.Changeset
  alias Ash.Resource.Info
  alias AshStoreroom.Store.Internal

  # The policy already refuses other callers. This also stops one that turns
  # authorization off, in a hook, because the policy answers first.
  def with_internal(changeset, fun) do
    case Internal.fetch(changeset) do
      {:ok, internal} -> fun.(internal)
      :error -> Changeset.before_action(changeset, &refuse/1, prepend?: true)
    end
  end

  defp refuse(changeset),
    do: Changeset.add_error(changeset, message: "only AshStoreroom runs this action")

  def write_keys(changeset, keys) do
    changeset
    |> Changeset.force_change_attributes(%{
      access_token_expires_at: keys.access_token_expires_at,
      refresh_token_expires_at: keys.refresh_token_expires_at,
      needs_reopen_at: nil
    })
    |> AshCloak.encrypt_and_set(:access_token, keys.access_token)
    |> AshCloak.encrypt_and_set(:refresh_token, keys.refresh_token)
  end

  @doc "Empties the columns, but not one whose table does not allow it."
  def clear(changeset, names) do
    for name <- names,
        Info.attribute(changeset.resource, name).allow_nil?,
        reduce: changeset do
      changeset -> Changeset.force_change_attribute(changeset, name, nil)
    end
  end

  def emit(changeset, signal, payload) do
    Changeset.after_action(changeset, fn changeset, store ->
      with :ok <- Ash.Signals.emit(changeset, AshStoreroom.Signals, signal, payload) do
        {:ok, store}
      end
    end)
  end
end
