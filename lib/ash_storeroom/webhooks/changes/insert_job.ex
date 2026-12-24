defmodule AshStoreroom.Webhooks.Changes.InsertJob do
  @moduledoc false
  # Saves the job in the delivery's transaction, so a crash between the two
  # never leaves a recorded webhook that nothing acts on.
  use Ash.Resource.Change

  alias Ash.Changeset
  alias AshStoreroom.Store.Internal

  @impl true
  def change(changeset, _opts, _context) do
    Changeset.after_action(changeset, fn changeset, delivery ->
      {:ok, %{job: {oban, job}}} = Internal.fetch(changeset)

      with {:ok, _job} <- Oban.insert(oban, job), do: {:ok, delivery}
    end)
  end
end
