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
          {:string, [~s({"id_token":"#{@token}"} ), inspect(id_token: @token), inspect(params)]},
          {:report, %{args: [@token, params]}},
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

  test "text Elixir cannot read stays, without its token" do
    for odd <- [0xD800, <<233>>] do
      assert %{msg: {:string, ["order 7", ^odd, piece]}} =
               hide({:string, ["order 7", odd, @address]})

      refute piece =~ @token
    end
  end

  test "hides it in what an error tracker reads" do
    event = %{
      level: :error,
      msg: {:string, "x"},
      meta: %{crash_reason: {:badarg, [{M, :f, [@token], []}]}, pid: 1}
    }

    assert %{meta: meta} = AshStoreroom.LogFilter.hide(event, [])
    assert meta == %{crash_reason: {:badarg, [{M, :f, ["[FILTERED]"], []}]}, pid: 1}
  end

  test "leaves a line that is no failure alone" do
    assert hide({:string, "all well"}, :info) == :ignore
  end
end
