defmodule MataraWeb.Floors.FloorLive do
  use MataraWeb, :live_view

  alias Matara.CrossContext
  alias MataraWeb.Components.Layouts.PageContainer
  alias MataraWeb.Components.MishkaTypography
  alias MataraWeb.Floors.FloorNotFoundError

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case CrossContext.get_floor(socket.assigns.current_scope, id) do
      {:ok, floor} -> {:ok, assign(socket, page_title: floor.name, floor: floor)}
      {:error, _reason} -> raise FloorNotFoundError
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} socket={@socket} section={:floors}>
      <PageContainer.page_container>
        <header class="space-y-2">
          <MishkaTypography.mishka_h1
            id="floor-title"
            size="text-3xl md:text-4xl"
            font_weight="font-extrabold"
            class="leading-tight wrap-anywhere"
          >
            {@floor.name}
          </MishkaTypography.mishka_h1>
          <p id="floor-default-revision" class="text-(--muted)">
            Default Revision {@floor.default_revision_number}
          </p>
        </header>
      </PageContainer.page_container>
    </Layouts.app>
    """
  end
end
