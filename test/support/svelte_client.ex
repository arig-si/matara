defmodule MataraWeb.SvelteClient do
  @moduledoc """
  Holds a LiveSvelte component's props the way the browser does with props diffing on:
  the full props at first, then the JSON patch of every change.

  The patches are the ones LiveSvelte puts in the diffs the LiveView pushes, read by
  tracing what its process sends, so none is skipped. Applying them is this module's own
  version of LiveSvelte's JavaScript.
  """

  import ExUnit.Assertions
  import Phoenix.LiveViewTest, only: [render: 1]

  def watch(view, name) do
    :erlang.trace(view.pid, true, [:send])
    LiveSvelte.Test.get_svelte(view, name: name).props
  end

  def patch(props, view) do
    render(view)
    delivered = :erlang.trace_delivered(view.pid)
    assert_receive {:trace_delivered, _, ^delivered}

    ops = Enum.filter(pushed_ops([]), &changes?(&1, props))
    assert ops != [], "the LiveView pushed no patch for these props"

    Enum.reduce(ops, props, &apply_op/2)
  end

  defp pushed_ops(ops) do
    receive do
      {:trace, _, :send, %Phoenix.Socket.Message{event: "diff", payload: payload}, _} ->
        pushed_ops(ops ++ patches(payload))

      {:trace, _, :send, _, _} ->
        pushed_ops(ops)
    after
      0 -> ops
    end
  end

  defp patches(%{} = map), do: map |> Enum.sort() |> Enum.flat_map(fn {_, v} -> patches(v) end)
  defp patches(list) when is_list(list), do: Enum.flat_map(list, &patches/1)

  defp patches(" data-props-diff=\"" <> rest) do
    rest |> String.trim_trailing("\"") |> unescape() |> Jason.decode!()
  end

  defp patches(_), do: []

  defp unescape(text) do
    Regex.replace(~r/&(quot|lt|gt|amp|#39);/, text, fn
      _, "quot" -> "\""
      _, "lt" -> "<"
      _, "gt" -> ">"
      _, "amp" -> "&"
      _, "#39" -> "'"
    end)
  end

  defp changes?(["test" | _], _props), do: false

  defp changes?([_, path | _], props),
    do: Map.has_key?(props, path |> String.split("/") |> Enum.at(1))

  defp apply_op([op, path, from], props) when op in ["move", "copy"],
    do: Jsonpatch.apply_patch!(%{op: op, from: from, path: path}, props)

  defp apply_op([op, path], props), do: Jsonpatch.apply_patch!(%{op: op, path: path}, props)

  defp apply_op([op, path, value], props),
    do: Jsonpatch.apply_patch!(%{op: op, path: path, value: value}, props)
end
