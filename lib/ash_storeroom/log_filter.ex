defmodule AshStoreroom.LogFilter do
  @moduledoc false
  # A LiveView that crashes while it connects is reported with its last message,
  # which holds the ID token and the page's address, where a second one can be.
  # Phoenix's parameter filter does not see reports.

  # The token in an address, and in a map that is text already.
  @token ~r/(id_token(?:=|%3D|\\?" => \\?"))[^"&\s\\]+/i
  @hidden "[FILTERED]"

  def hide(%{level: level} = event, _opts) when level in [:error, :critical, :alert, :emergency],
    do: %{event | msg: message(event.msg)}

  def hide(_event, _opts), do: :ignore

  defp message({:string, text}) do
    {:string, text |> IO.chardata_to_string() |> walk()}
  rescue
    # Erlang takes a filter away for good when it fails.
    _error in [ArgumentError, UnicodeConversionError] -> {:string, "[a log line that is no text]"}
  end

  defp message({:report, report}), do: {:report, walk(report)}
  defp message({format, args}) when is_list(args), do: {format, walk(args)}

  defp walk(%{"id_token" => _} = map), do: walk_map(%{map | "id_token" => @hidden})
  defp walk(map) when is_map(map), do: walk_map(map)
  defp walk([head | tail]), do: [walk(head) | walk(tail)]
  defp walk(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> walk() |> List.to_tuple()
  defp walk(text) when is_binary(text), do: String.replace(text, @token, "\\1#{@hidden}")
  defp walk(term), do: term

  # `:maps.map/2` keeps a struct's own type.
  defp walk_map(map), do: :maps.map(fn _key, value -> walk(value) end, map)
end
