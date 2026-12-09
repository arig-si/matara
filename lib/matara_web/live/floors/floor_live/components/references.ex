defmodule MataraWeb.Floors.FloorLive.Components.References do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.Components.MishkaBadge, only: [mishka_badge: 1]
  import MataraWeb.Components.MishkaList, only: [mishka_li: 1, mishka_ul: 1]
  import MataraWeb.Components.MishkaTypography, only: [mishka_p: 1]

  alias MataraWeb.Floors.FloorLive.Components.Section

  attr :secrets, :list, required: true
  attr :extensions, :list, required: true

  def references(assigns) do
    ~H"""
    <Section.section id="floor-references" title="Secrets and Extensions">
      <.mishka_p :if={@secrets == [] and @extensions == []} class="text-(--muted)">
        This Revision refers to no secrets and no Extensions.
      </.mishka_p>
      <.mishka_ul
        :if={@secrets != []}
        id="floor-secret-references"
        variant="base"
        border="none"
        class="space-y-1"
      >
        <.mishka_li :for={secret <- @secrets} icon="hero-key" icon_class="size-4 shrink-0">
          {secret.name}
          <span class="text-(--muted)">· used by {Enum.join(secret.stations, ", ")}</span>
          <.state set?={secret.set} yes="Set" no="Not set" />
        </.mishka_li>
      </.mishka_ul>
      <.mishka_ul
        :if={@extensions != []}
        id="floor-extension-references"
        variant="base"
        border="none"
        class="space-y-1"
      >
        <.mishka_li
          :for={extension <- @extensions}
          icon="hero-puzzle-piece"
          icon_class="size-4 shrink-0"
        >
          {extension.identifier}
          <.state set?={extension.registered} yes="Registered" no="Not registered" />
        </.mishka_li>
      </.mishka_ul>
    </Section.section>
    """
  end

  attr :set?, :boolean, required: true
  attr :yes, :string, required: true
  attr :no, :string, required: true

  defp state(assigns) do
    ~H"""
    <.mishka_badge
      size="extra_small"
      color={if @set?, do: "success", else: "warning"}
      variant="outline"
    >
      {if @set?, do: @yes, else: @no}
    </.mishka_badge>
    """
  end
end
