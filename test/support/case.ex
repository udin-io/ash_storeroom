defmodule AshStoreroom.Case do
  @moduledoc false
  use ExUnit.CaseTemplate

  alias AshStoreroom.{OtherTestApp, TestApp}

  using do
    quote do
      import AshStoreroom.Case
      import ExUnit.CaptureLog
      alias AshStoreroom.{OtherTestApp, TestApp}
    end
  end

  setup do
    configure(TestApp, TestApp.settings())
    configure(OtherTestApp, OtherTestApp.settings())
    :ok
  end

  @doc "Puts `settings` in the app's config until the test ends."
  def configure(app, settings) do
    before = Application.get_env(:ash_storeroom, app)
    Application.put_env(:ash_storeroom, app, settings)

    ExUnit.Callbacks.on_exit(fn ->
      if before,
        do: Application.put_env(:ash_storeroom, app, before),
        else: Application.delete_env(:ash_storeroom, app)
    end)
  end

  def change_settings(app, changes) do
    configure(app, Keyword.merge(Application.get_env(:ash_storeroom, app), changes))
  end

  @doc "Runs `fun` and returns `{result, everything logged, debug lines included}`."
  def with_all_logs(fun) do
    ExUnit.CaptureLog.with_log([level: :debug], fun)
  end
end
