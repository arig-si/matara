defmodule MataraWeb.Components.Dropdown do
  @moduledoc """
  The `MataraWeb.Components.Dropdown` module provides a customizable dropdown component
  built using Phoenix LiveView. It allows you to create dropdown menus with different styles,
  positions, and behaviors, supporting various customization options through attributes and slots.

  This module facilitates creating and managing dropdown components in a
  Phoenix LiveView application with flexible customization options.

  **Documentation:** https://mishka.tools/chelekom/docs/dropdown
  """

  use Phoenix.Component
  alias Phoenix.LiveView.JS

  @doc """
  A `dropdown` component that displays a list of options or content when triggered.
  It can be activated by a click or hover, and positioned in various directions relative to its parent.

  ## Examples

  ```elixir
  <.dropdown
    id="dropdown-right"
    relative="relative"
    position="right"
    space="small"
    rounded="large"
    width="w-full"
    padding="extra_small"
  >
    <:trigger>Dropdown Button</:trigger>

    <:content>
      <.list size="small">
        <:item padding="extra_small" icon="hero-envelope">Dashboard</:item>
        <:item padding="extra_small" icon="hero-camera">Settings</:item>
        <:item padding="extra_small" icon="hero-camera">Earning</:item>
        <:item padding="extra_small" icon="hero-calendar">Sign out</:item>
      </.list>
    </:content>
  </.dropdown>

  <.dropdown
    id="dropdown-button"
    relative="relative"
    clickable
    space="small"
    rounded="large"
    width="w-full"
    padding="extra_small"
  >
    <:trigger>Dropdown Button</:trigger>

    <:content>
      <.list size="small">
        <:item padding="extra_small" icon="hero-envelope">Dashboard</:item>
        <:item padding="extra_small" icon="hero-camera">Settings</:item>
        <:item padding="extra_small" icon="hero-camera">Earning</:item>
        <:item padding="extra_small" icon="hero-calendar">Sign out</:item>
      </.list>
    </:content>
  </.dropdown>
  ```
  """
  @doc type: :component
  attr :id, :string,
    required: true,
    doc: "A unique identifier is used to manage state and interaction"

  attr :class, :any, default: nil, doc: "Custom CSS class for additional styling"
  attr :width, :string, default: "w-fit", doc: "Determines the element width"
  attr :position, :string, default: "bottom", doc: "Determines the element position"
  attr :relative, :string, default: nil, doc: "Custom relative position for the dropdown"

  attr :clickable, :boolean,
    default: true,
    doc: "Determines if the element can be activated on click"

  attr :smart_position, :boolean,
    default: false,
    doc: "Enables and disables smart position"

  attr :nomobile, :boolean,
    default: false,
    doc: "Controls whether the dropdown is disabled on mobile devices"

  attr :variant, :string, default: "base", doc: "Determines the style"
  attr :color, :string, default: "natural", doc: "Determines color theme"
  attr :rounded, :string, default: "", doc: "Determines the border radius"

  attr :size, :string,
    default: "",
    doc:
      "Determines the overall size of the elements, including padding, font size, and other items"

  attr :space, :string, default: "", doc: "Space between items"

  attr :font_weight, :string,
    default: "font-normal",
    doc: "Determines custom class for the font weight"

  attr :padding, :string, default: "none", doc: "Determines padding for items"
  attr :border, :string, default: "extra_small", doc: "Determines border style"

  attr :rest, :global,
    doc:
      "Global attributes can define defaults which are merged with attributes provided by the caller"

  slot :inner_block, required: false, doc: "Inner block that renders HEEx content"

  slot :trigger, required: false do
    attr :class, :any, doc: "Custom CSS class for additional styling"
  end

  slot :content, required: false do
    attr :class, :any, doc: "Custom CSS class for additional styling"
  end

  def dropdown(assigns) do
    ~H"""
    <div
      id={@id}
      data-position={@position || "bottom"}
      data-floating-type="dropdown"
      data-clickable={to_string(@clickable)}
      data-smart-position={to_string(@smart_position)}
      phx-hook="Floating"
      data-pb-open={JS.dispatch("chelekom:open", to: "##{@id}")}
      data-pb-close={JS.dispatch("chelekom:close", to: "##{@id}")}
      data-pb-toggle={JS.dispatch("chelekom:toggle", to: "##{@id}")}
      class={[
        "relative [&>.dropdown-content]:invisible [&>.dropdown-content]:opacity-0",
        "[&>.dropdown-content.show-dropdown]:visible [&>.dropdown-content.show-dropdown]:opacity-100",
        (!@nomobile && @position == "left") ||
          (@position == "right" && dropdown_mobile_position(@position)),
        @relative,
        @width,
        @class
      ]}
      {@rest}
    >
      <button
        :for={trigger <- @trigger}
        id={"#{@id}-trigger"}
        type="button"
        aria-haspopup="menu"
        aria-expanded="false"
        aria-controls={"#{@id}-dropdown-content"}
        data-floating-trigger="true"
        class={["dropdown-trigger", trigger[:class]]}
      >
        {render_slot(trigger)}
      </button>

      <div
        :for={content <- @content}
        id={@id && "#{@id}-dropdown-content"}
        role="menu"
        tabindex="-1"
        aria-orientation="vertical"
        aria-labelledby={"#{@id}-trigger"}
        aria-hidden="true"
        data-floating-content="true"
        hidden
        class={[
          "dropdown-content transition-all ease-in-out",
          space_class(@space),
          color_variant(@variant, @color),
          rounded_size(@rounded),
          size_class(@size),
          width_class(@width),
          border_class(@border, @variant),
          padding_size(@padding),
          @font_weight,
          content[:class]
        ]}
        {@rest}
      >
        {render_slot(content)}
      </div>
      {render_slot(@inner_block)}
    </div>
    """
  end

  defp dropdown_mobile_position("left") do
    [
      "md:[&>.dropdown-content]:right-full md:[&>.dropdown-content]:top-0",
      "md:[&>.dropdown-content]:-translate-x-[5%]",
      "[&>.dropdown-content]:top-full [&>.dropdown-content]:left-1/2",
      "[&>.dropdown-content]:translate-x-1/2 [&>.dropdown-content]:translate-y-[6px]"
    ]
  end

  defp dropdown_mobile_position("right") do
    [
      "md:[&>.dropdown-content]:left-full md:[&>.dropdown-content]:top-0",
      "md:[&>.dropdown-content]:translate-x-[5%]",
      "[&>.dropdown-content]:top-full [&>.dropdown-content]:left-1/2",
      "[&>.dropdown-content]:-translate-x-1/2 [&>.dropdown-content]:translate-y-[6px]"
    ]
  end

  defp border_class(_, variant) when variant in ["default", "shadow", "gradient"], do: nil

  defp border_class("none", _), do: nil
  defp border_class("extra_small", _), do: "border"
  defp border_class("small", _), do: "border-2"
  defp border_class("medium", _), do: "border-[3px]"
  defp border_class("large", _), do: "border-4"
  defp border_class("extra_large", _), do: "border-[5px]"
  defp border_class(params, _) when is_binary(params), do: params

  defp rounded_size("extra_small"), do: "rounded-xs"

  defp rounded_size("small"), do: "rounded-sm"

  defp rounded_size("medium"), do: "rounded-md"

  defp rounded_size("large"), do: "rounded-lg"

  defp rounded_size("extra_large"), do: "rounded-xl"

  defp rounded_size("none"), do: nil

  defp rounded_size(params) when is_binary(params), do: params

  defp size_class("extra_small"), do: "text-[12px]"

  defp size_class("small"), do: "text-[13px]"

  defp size_class("medium"), do: "text-[14px]"

  defp size_class("large"), do: "text-[15px]"

  defp size_class("extra_large"), do: "text-[16px]"

  defp size_class(params) when is_binary(params), do: params

  defp padding_size("extra_small"), do: "p-2"

  defp padding_size("small"), do: "p-3"

  defp padding_size("medium"), do: "p-4"

  defp padding_size("large"), do: "p-5"

  defp padding_size("extra_large"), do: "p-6"

  defp padding_size("none"), do: nil

  defp padding_size(params) when is_binary(params), do: params

  defp width_class("extra_small"), do: "lg:min-w-48"
  defp width_class("small"), do: "lg:min-w-52"
  defp width_class("medium"), do: "lg:min-w-56"
  defp width_class("large"), do: "lg:min-w-60"
  defp width_class("extra_large"), do: "lg:min-w-64"
  defp width_class("double_large"), do: "lg:min-w-72"
  defp width_class("triple_large"), do: "lg:min-w-80"
  defp width_class("quadruple_large"), do: "lg:min-w-96"
  defp width_class("full"), do: "w-full"
  defp width_class(params) when is_binary(params), do: params

  defp space_class("extra_small"), do: "space-y-2"

  defp space_class("small"), do: "space-y-3"

  defp space_class("medium"), do: "space-y-4"

  defp space_class("large"), do: "space-y-5"

  defp space_class("extra_large"), do: "space-y-6"

  defp space_class(params) when is_binary(params), do: params

  defp color_variant("base", _) do
    [
      "bg-white text-base-text-light border-base-border-light shadow-xs",
      "dark:bg-base-bg-dark dark:text-base-text-dark dark:border-base-border-dark"
    ]
  end

  defp color_variant(params, _) when is_binary(params), do: params
end
