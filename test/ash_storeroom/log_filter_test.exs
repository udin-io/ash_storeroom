defmodule AshStoreroom.LogFilterTest do
  use ExUnit.Case, async: true

  @token "eyJhbGci.eyJhdWQi.c2ln-_"
  @address "https://app.example.com/?host=a&id_token=#{@token}&embedded=1"

  defp hide(msg, level \\ :error),
    do: AshStoreroom.LogFilter.hide(%{level: level, msg: msg, meta: %{}}, [])

  test "hides the token in every shape a report has, and nothing else" do
    params = %{"id_token" => @token, "url" => @address, "shop" => "shoes"}

    for msg <- [
          {:string, inspect(params)},
          {:string, inspect(inspect(params))},
          {:string, ["Last message: ", inspect(params)]},
          {:report, %{label: {:gen_server, :terminate}, last_message: {:mount, params}}},
          {:report, [reason: {:badarg, [params | :improper]}]},
          {~c"~p", [params]}
        ] do
      text = msg |> hide() |> inspect(limit: :infinity, printable_limit: :infinity)
      refute text =~ @token
      assert text =~ "[FILTERED]"
      assert text =~ "embedded=1"
      assert text =~ "shoes"
    end
  end

  test "keeps an exception an exception" do
    error = %RuntimeError{message: "no answer from #{@address}"}

    assert %{msg: {:report, %{reason: %RuntimeError{message: text}}}} =
             hide({:report, %{reason: error}})

    refute text =~ @token
  end

  test "text Elixir cannot read does not take the filter away" do
    assert %{msg: {:string, _}} = hide({:string, [0xD800]})
    assert %{msg: {:string, _}} = hide({:string, <<255>>})
  end

  test "leaves a line that is no failure alone" do
    assert hide({:string, "all well"}, :info) == :ignore
  end
end
