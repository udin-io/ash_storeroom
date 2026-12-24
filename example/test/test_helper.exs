{:ok, _} = Application.ensure_all_started(:example)
{:ok, _} = PhoenixTest.Playwright.Supervisor.start_link()
Ecto.Adapters.SQL.Sandbox.mode(Example.Repo, :manual)
ExUnit.start()
