defmodule AshStoreroom.LogFilter do
  @moduledoc false
  # A LiveView that crashes while it connects is reported with its last message,
  # which holds the ID token and the page's address, where a second one can be.
  # Phoenix's parameter filter does not see reports. So an error loses every
  # signed token, whatever stands around it.

  # Three parts of base64, and the first one starts with `{"`.
  @token ~r/eyJ[\w-]*\.[\w-]+\.[\w-]+/
  @hidden "[FILTERED]"

  def hide(%{level: level} = event, _opts) when level in [:error, :critical, :alert, :emergency],
    do: %{event | msg: message(event.msg), meta: meta(event.meta)}

  def hide(_event, _opts), do: :ignore

  # Error trackers read this one.
  defp meta(%{crash_reason: reason} = meta), do: %{meta | crash_reason: walk(reason)}
  defp meta(meta), do: meta

  defp message({:string, text}) do
    {:string, text |> IO.chardata_to_string() |> walk()}
  rescue
    # Not one text, so each piece on its own.
    _error in [ArgumentError, UnicodeConversionError] -> {:string, walk(text)}
  end

  defp message({:report, report}), do: {:report, walk(report)}
  defp message({format, args}) when is_list(args), do: {format, walk(args)}

  # `:maps.map/2` keeps a struct's own type.
  defp walk(map) when is_map(map), do: :maps.map(fn _key, value -> walk(value) end, map)
  defp walk([head | tail]), do: [walk(head) | walk(tail)]
  defp walk(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> walk() |> List.to_tuple()
  defp walk(text) when is_binary(text), do: String.replace(text, @token, @hidden)
  defp walk(term), do: term
end
