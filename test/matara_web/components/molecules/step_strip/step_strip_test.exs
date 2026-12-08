defmodule MataraWeb.Components.Molecules.StepStripTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias MataraWeb.Components.Molecules.StepStrip

  defp strip(steps),
    do: render_component(&StepStrip.step_strip/1, label: "Progress", steps: steps)

  defp doc(steps), do: steps |> strip() |> LazyHTML.from_fragment()

  defp texts(doc, selector),
    do: doc |> LazyHTML.query(selector) |> Enum.map(&String.trim(LazyHTML.text(&1)))

  test "each step carries its status and the current one is marked" do
    doc =
      doc([
        %{label: "A", status: :done},
        %{label: "B", status: :current},
        %{label: "C", status: :todo},
        %{label: "D", status: :stopped}
      ])

    assert doc
           |> LazyHTML.query("li[data-step-status]")
           |> Enum.map(&hd(LazyHTML.attribute(&1, "data-step-status"))) ==
             ["done", "current", "todo", "stopped"]

    assert doc |> LazyHTML.query("li[aria-current='step']") |> Enum.count() == 1

    html = LazyHTML.to_html(doc)
    assert html =~ "done"
    assert html =~ "current"
    assert html =~ "still to come"
    assert html =~ "stopped here"
  end

  test "steps without a text or mark have no notes" do
    refute strip([%{label: "A", status: :done}]) =~ "step-strip-note"
  end

  test "notes list the current step first and name the others" do
    html =
      strip([
        %{label: "Submitted", status: :done, text: "Dec 2\n$1.00"},
        %{
          label: "In work",
          status: :current,
          text: "Second attempt",
          mark: "1 Ask",
          mark_href: "#needs"
        },
        %{label: "Accepted", status: :todo}
      ])

    doc = LazyHTML.from_fragment(html)
    notes = texts(doc, ".step-strip-notes > *")

    assert [current, other] = notes
    assert current =~ "Second attempt"
    assert current =~ "1 Ask"
    refute current =~ "In work"
    assert other =~ "Submitted"
    assert other =~ "Dec 2 · $1.00"
    assert html =~ ~s(href="#needs")
  end

  test "edges are marked on the strip" do
    html =
      strip([
        %{label: "A", status: :done},
        %{label: "B", status: :current, edge: "round 2"}
      ])

    assert html =~ "round 2"
    assert html =~ ~s(data-has-edges)
    assert html =~ "--step-strip-steps: 2"
  end
end
