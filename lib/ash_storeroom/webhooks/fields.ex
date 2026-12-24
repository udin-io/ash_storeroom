defmodule AshStoreroom.Webhooks.Fields do
  @moduledoc false

  @doc """
  Keeps the fields `paths` name.

      iex> AshStoreroom.Webhooks.Fields.take(
      ...>   %{"id" => 1, "email" => "a@b.c", "line_items" => [%{"sku" => "S", "name" => "N"}]},
      ...>   ["id", "line_items.sku"]
      ...> )
      %{"id" => 1, "line_items" => [%{"sku" => "S"}]}
  """
  def take(body, paths) when is_list(paths) do
    paths
    |> Enum.map(&String.split(&1, "."))
    |> then(&keep(body, &1))
  end

  @doc """
  Drops the character U+0000, which JSON allows and Postgres refuses in a job.

      iex> AshStoreroom.Webhooks.Fields.without_nul(%{"a" => ["b\\0"]})
      %{"a" => ["b"]}
  """
  def without_nul(value) when is_binary(value), do: String.replace(value, "\0", "")
  def without_nul(list) when is_list(list), do: Enum.map(list, &without_nul/1)

  def without_nul(map) when is_map(map) and not is_struct(map),
    do: Map.new(map, fn {key, value} -> {without_nul(key), without_nul(value)} end)

  def without_nul(value), do: value

  defp keep(%{} = map, paths) do
    for {key, rests} <- Enum.group_by(paths, &hd/1, &tl/1), Map.has_key?(map, key), into: %{} do
      value = map[key]
      {key, if([] in rests, do: value, else: keep(value, rests))}
    end
  end

  defp keep(list, paths) when is_list(list), do: Enum.map(list, &keep(&1, paths))
  # The path goes deeper than the body does, so nobody named this value.
  defp keep(_value, _paths), do: nil
end
