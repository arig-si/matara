defmodule MataraWeb.Floors.FloorLive.Components.EditModal do
  @moduledoc false
  use MataraWeb, :html

  import MataraWeb.Components.MishkaAlert, only: [mishka_alert: 1]
  import MataraWeb.Components.MishkaButton, only: [mishka_button: 1]
  import MataraWeb.Components.MishkaDivider, only: [mishka_divider: 1]
  import MataraWeb.Components.MishkaModal, only: [mishka_modal: 1]
  import MataraWeb.Components.MishkaNativeSelect, only: [mishka_native_select: 1]
  import MataraWeb.Components.MishkaTextField, only: [mishka_text_field: 1]
  import MataraWeb.Components.MishkaTypography, only: [mishka_p: 1]

  attr :data, :map, required: true

  def edit_modal(assigns) do
    ~H"""
    <.mishka_modal
      id="floor-edit"
      title={if @data.confirming?, do: "Delete Floor", else: "Edit Floor"}
      size="large"
      rounded="medium"
      padding="large"
      inner_wrapper_class="px-4"
      show
      on_cancel={JS.push("close_edit")}
    >
      <div class="space-y-4 wrap-anywhere">
        <.mishka_alert
          :if={@data.error}
          id="floor-edit-error"
          kind={:danger}
          variant="bordered"
          size="small"
          padding="extra_small"
        >
          {@data.error}
        </.mishka_alert>
        <.confirm :if={@data.confirming?} name={@data.floor_name} />
        <.fields :if={!@data.confirming?} data={@data} />
      </div>
    </.mishka_modal>
    """
  end

  attr :data, :map, required: true

  defp fields(assigns) do
    ~H"""
    <form
      id="floor-edit-form"
      class="space-y-4"
      phx-change="change_floor"
      phx-submit="save_floor"
      autocomplete="off"
    >
      <.mishka_text_field
        id="floor-edit-name"
        name="floor[name]"
        label="Name"
        value={@data.name}
        errors={@data.name_errors}
        size="medium"
        rounded="small"
        phx-debounce="300"
      />
      <.mishka_native_select
        id="floor-edit-revision"
        name="floor[default_revision_id]"
        label="Default Revision"
        errors={@data.revision_errors}
        size="medium"
        rounded="small"
      >
        <:option
          :for={revision <- @data.revisions}
          value={revision.id}
          selected={revision.id == @data.revision_id}
        >
          Revision {revision.number}{if revision.frozen, do: " (frozen)"}
        </:option>
      </.mishka_native_select>
      <.mishka_button
        type="submit"
        variant="default"
        color="primary"
        rounded="rounded-control"
        phx-disable-with="Saving…"
      >
        Save
      </.mishka_button>
    </form>
    <.mishka_divider margin="none" />
    <.mishka_button
      id="floor-delete"
      type="button"
      variant="outline"
      color="danger"
      rounded="rounded-control"
      phx-click="ask_delete"
    >
      Delete Floor
    </.mishka_button>
    """
  end

  attr :name, :string, required: true

  defp confirm(assigns) do
    ~H"""
    <div id="floor-delete-confirm" class="space-y-4">
      <.mishka_p>Delete the Floor <strong>{@name}</strong>? This cannot be undone.</.mishka_p>
      <div class="flex flex-wrap gap-2.5">
        <.mishka_button
          id="floor-delete-yes"
          type="button"
          variant="default"
          color="danger"
          rounded="rounded-control"
          phx-click="delete_floor"
          phx-disable-with="Deleting…"
        >
          Delete Floor
        </.mishka_button>
        <.mishka_button
          id="floor-delete-no"
          type="button"
          variant="outline"
          color="natural"
          rounded="rounded-control"
          phx-click="keep_floor"
        >
          Keep Floor
        </.mishka_button>
      </div>
    </div>
    """
  end
end
