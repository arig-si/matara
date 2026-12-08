defmodule MataraWeb.Components.Molecules.SummaryCardsTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias MataraWeb.Components.Molecules.{BudgetCard, StateLine, WorkItemsCard}

  defp doc(html), do: LazyHTML.from_fragment(html)

  defp text(doc, selector),
    do: doc |> LazyHTML.query(selector) |> LazyHTML.text() |> String.trim()

  describe "state_line" do
    test "names the current step, how long it has lasted and the next step" do
      html =
        render_component(&StateLine.state_line/1,
          state: "in_work",
          label: "In work",
          duration: "2 min",
          note: "second attempt",
          next: "Delivered"
        )

      assert doc(html) |> text(".state-line") =~ "In work for 2 min, second attempt"
      assert doc(html) |> text(".state-line-next") == "→ next: Delivered"
      assert html =~ ~s(data-work-state="in_work")
    end

    test "an ended Work Order shows when it ended and no next step" do
      html =
        render_component(&StateLine.state_line/1,
          state: "accepted",
          label: "Accepted",
          at: "Dec 8, 12:35 UTC"
        )

      assert doc(html) |> text(".state-line") =~ "Accepted"
      assert doc(html) |> text(".state-line") =~ "Dec 8, 12:35 UTC"
      refute html =~ "next:"
    end
  end

  describe "budget_card" do
    defp budget(over?) do
      render_component(&BudgetCard.budget_card/1,
        id: "budget",
        spent_nano: 600_000_000,
        budget_nano: 1_500_000_000,
        over?: over?
      )
    end

    test "shows spent of budget, the percent and the meter" do
      html = budget(false)

      assert doc(html) |> text("#budget") =~ "$0.60"
      assert doc(html) |> text("#budget") =~ "of $1.50 · 40%"
      assert html =~ ~s(role="meter")
      refute html =~ "Over budget"
    end

    test "marks the card when the budget is used up" do
      assert budget(true) =~ "Over budget"
    end
  end

  describe "work_items_card" do
    test "shows done of total and leaves out counts that are zero" do
      html =
        render_component(&WorkItemsCard.work_items_card/1,
          id: "items",
          done: 1,
          total: 5,
          now: [{"working", 2}, {"waiting for you", 0}, {"on hold", 1}]
        )

      assert doc(html) |> text("#items") =~ "1 of 5"
      assert doc(html) |> text(".work-items-card-now") == "2 working · 1 on hold"
    end

    test "has no breakdown when nothing is happening" do
      html = render_component(&WorkItemsCard.work_items_card/1, id: "items", done: 2, total: 2)

      refute html =~ "work-items-card-now"
    end
  end
end
