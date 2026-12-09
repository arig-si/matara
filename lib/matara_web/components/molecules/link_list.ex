defmodule MataraWeb.Components.Molecules.LinkList do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.Components.MishkaList, only: [mishka_li: 1, mishka_ul: 1]

  attr :links, :list, required: true, doc: "maps with :label and :href"
  attr :class, :any, default: nil
  attr :rest, :global

  def link_list(assigns) do
    ~H"""
    <.mishka_ul variant="base" border="none" class={["space-y-1", @class]} {@rest}>
      <.mishka_li :for={link <- @links} icon="hero-paper-clip" icon_class="size-4 shrink-0">
        <a href={link.href} class="theme-link">{link.label}</a>
      </.mishka_li>
    </.mishka_ul>
    """
  end
end
