defmodule MataraWeb.Floors.FloorLive.Components.Skills do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.Components.MishkaList, only: [mishka_li: 1, mishka_ul: 1]
  import MataraWeb.Components.MishkaTypography, only: [mishka_p: 1]

  alias MataraWeb.Floors.FloorLive.Components.Section

  attr :skills, :list, required: true

  def skills(assigns) do
    ~H"""
    <Section.section id="floor-skills" title="Skills">
      <.mishka_p :if={@skills == []} class="text-(--muted)">This Revision has no Skills.</.mishka_p>
      <.mishka_ul :if={@skills != []} variant="base" border="none" class="space-y-1">
        <.mishka_li :for={name <- @skills} icon="hero-sparkles" icon_class="size-4 shrink-0">
          {name}
        </.mishka_li>
      </.mishka_ul>
    </Section.section>
    """
  end
end
