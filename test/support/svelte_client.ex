defmodule MataraWeb.SvelteClient do
  @moduledoc """
  Holds a LiveSvelte component's props the way the browser does with props diffing on:
  the full props at first, then the JSON patch of each change.
  """

  import Phoenix.LiveViewTest, only: [render: 1]

  def props(view, name), do: LiveSvelte.Test.get_svelte(view, name: name).props

  def patch(props, view, name) do
    case diff(view, name) do
      [] -> Map.merge(props, props(view, name))
      ops -> Enum.reduce(ops, props, &apply_op/2)
    end
  end

  def diff(view, name) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(~s([data-name="#{name}"]))
    |> LazyHTML.attribute("data-props-diff")
    |> List.first("[]")
    |> Jason.decode!()
  end

  defp apply_op(["test" | _], props), do: props

  defp apply_op([op, path, from], props) when op in ["move", "copy"],
    do: Jsonpatch.apply_patch!(%{op: op, from: from, path: path}, props)

  defp apply_op([op, path], props), do: Jsonpatch.apply_patch!(%{op: op, path: path}, props)

  defp apply_op([op, path, value], props),
    do: Jsonpatch.apply_patch!(%{op: op, path: path, value: value}, props)
end
