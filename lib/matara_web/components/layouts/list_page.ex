defmodule MataraWeb.Components.Layouts.ListPage do
  @moduledoc false
  use MataraWeb, :html

  alias MataraWeb.Components.Layouts.PageContainer
  alias MataraWeb.Components.MishkaCard
  alias MataraWeb.Components.MishkaTypography

  attr :flash, :map, required: true
  attr :socket, :any, required: true
  attr :section, :atom, required: true
  attr :id, :string, required: true, doc: "prefix of the ids of the title and the panel"
  attr :title, :string, required: true
  slot :inner_block, required: true

  def list_page(assigns) do
    ~H"""
    <Layouts.app flash={@flash} socket={@socket} section={@section}>
      <PageContainer.page_container>
        <header class="mb-(--panel-gap)">
          <MishkaTypography.mishka_h1
            id={"#{@id}-title"}
            size="text-3xl md:text-4xl"
            font_weight="font-extrabold"
            class="leading-tight"
          >
            {@title}
          </MishkaTypography.mishka_h1>
        </header>

        <MishkaCard.mishka_card
          id={"#{@id}-panel"}
          padding="extra_large"
          rounded="medium"
          aria-labelledby={"#{@id}-title"}
          phx-hook=".PreserveFocus"
        >
          {render_slot(@inner_block)}
        </MishkaCard.mishka_card>
      </PageContainer.page_container>
    </Layouts.app>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".PreserveFocus">
      export default {
        beforeUpdate() {
          const active = document.activeElement
          this.active = this.el.contains(active) ? active : null
        },
        updated() {
          // Moving an existing row can blur its focused link or timestamp.
          if (this.active?.isConnected && document.activeElement === document.body) {
            this.active.focus({preventScroll: true})
          }
          this.active = null
        }
      }
    </script>
    """
  end
end
