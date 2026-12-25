defmodule AshStoreroom.Components do
  @moduledoc """
  The markup Shopify's App Bridge and the library's JavaScript look for.
  """

  use Phoenix.Component

  alias AshStoreroom.App

  @doc """
  Loads App Bridge. Put it first in the `<head>` of your embedded pages'
  layout, before your own script. Shopify wants it from its own address, and
  loaded before anything else.
  """
  attr(:app, :atom, required: true, doc: "your `AshStoreroom.App` module")

  def app_bridge(assigns) do
    assigns = assign(assigns, :client_id, App.settings!(assigns.app).client_id)

    ~H"""
    <meta name="shopify-api-key" content={@client_id} />
    <script src="https://cdn.shopify.com/shopifycloud/app-bridge.js">
    </script>
    """
  end

  @doc """
  Shopify's save bar. It shows once someone changes a field of a form that has
  the hook, and goes when the server says the form is saved.

      <AshStoreroom.Components.save_bar on_discard="discard" />

      <.form
        for={@form}
        id="settings"
        phx-change="validate"
        phx-submit="save"
        phx-hook="AshStoreroomSavedForm"
      >
        <.input field={@form[:name]} label="Name" />
      </.form>

  In the event that saves:

      {:noreply, socket |> assign(form: new_form) |> AshStoreroom.Live.form_saved("settings")}

  When the save fails, do nothing, and the bar stays. Discard puts every field
  back in the browser. In the `on_discard` event, assign a new form from the
  stored values. A page has one bar for all its forms.
  """
  attr(:id, :string, default: "save-bar")
  attr(:save, :string, default: "Save", doc: "the text of the first button")
  attr(:discard, :string, default: "Discard", doc: "the text of the second button")

  attr(:on_discard, :string,
    default: nil,
    doc: "an event for the LiveView after a discard, for example to drop its error messages"
  )

  def save_bar(assigns) do
    ~H"""
    <ui-save-bar
      id={@id}
      phx-hook="AshStoreroomSaveBar"
      phx-update="ignore"
      data-discard={@on_discard}
    >
      <button type="button" variant="primary">{@save}</button>
      <button type="button">{@discard}</button>
    </ui-save-bar>
    """
  end

  @doc """
  Marks a page that has no valid token, so the library's JavaScript gets one
  and loads the page again.
  """
  def needs_token(assigns) do
    ~H"""
    <div data-ash-storeroom-needs-token hidden></div>
    """
  end

  @doc false
  def refused(assigns) do
    ~H"""
    <.needs_token />
    <main :if={@try_again?}>
      <h1>This page could not open</h1>
      <p>Wait a minute, and then load it again.</p>
    </main>
    <main :if={not @try_again?}>
      <h1>Open this app from your Shopify admin</h1>
      <p>Go to your store's admin, choose Apps, and open the app there.</p>
    </main>
    """
  end
end
