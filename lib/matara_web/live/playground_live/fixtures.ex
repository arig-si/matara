defmodule MataraWeb.PlaygroundLive.Fixtures do
  @moduledoc """
  Made-up rows for the views in the playground, in the props the views take.
  """

  alias Matara.Money
  alias MataraWeb.Moment

  @page_size 6
  @dollar 1_000_000_000

  def page_size, do: @page_size

  def orders(href, now) do
    [
      order("needs-you", "in_review", "Quack-proof the meeting room", "Pond maintenance",
        created: 3 * 3600,
        spent: 6,
        budget: 20
      ),
      order("needs-you", "in_work", "Restock the pond-side snack bar", "Snack bar",
        created: 40 * 60,
        asks: 2,
        approvals: 1,
        spent: 2,
        budget: 10
      ),
      order("other-open", "in_work", "Replace the reed filters in tank B", "Pond maintenance",
        created: 30,
        spent: 1,
        budget: 15
      ),
      order("other-open", "in_handoff", "Paint the opening signs", "Signs",
        created: 26 * 3600,
        spent: 0,
        budget: 8
      ),
      order("other-open", "blocked", "Order a new pump", "Pond maintenance",
        created: 5 * 3600,
        spent: 3,
        budget: 12
      ),
      order("other-open", "paused", "Count every duck on the north bank twice over", "Census",
        created: 9 * 86_400,
        spent: 5,
        budget: 5
      ),
      order("other-open", "pushed_back", "Teach the ducks to file expenses", "Census",
        created: 2 * 86_400,
        spent: 1,
        budget: 30
      ),
      order("ended", "accepted", "Order 400 rubber ducks", "Snack bar",
        created: 4 * 86_400,
        ended: 3 * 86_400,
        spent: 9,
        budget: 10
      ),
      order("ended", "cancelled", "Heated nest boxes", "Pond maintenance",
        created: 20 * 86_400,
        ended: 19 * 86_400,
        spent: 0,
        budget: 40
      )
    ]
    |> Enum.with_index(1)
    |> Enum.map(fn {order, n} ->
      %{order | id: "order-#{n}", href: href.("order-#{n}")}
      |> Map.update!(:created, &ago(&1, now))
      |> Map.update!(:ended, &ago(&1, now))
    end)
  end

  def floors(href, now) do
    [
      floor("Census", 1, 1, 2, open: 2, needs_you: 0, submitted: 2 * 86_400),
      floor("Pond maintenance", 4, 4, 5, open: 4, needs_you: 1, submitted: 30),
      floor("Signs", 2, 3, 3, open: 1, needs_you: 0, submitted: 26 * 3600),
      floor("Snack bar", 1, 2, 4, open: 1, needs_you: 1, submitted: 40 * 60),
      floor("Waterfowl relations and very long names that wrap", nil, 0, 0,
        open: 0,
        needs_you: 0,
        submitted: nil
      ),
      floor("Winter quarters", 3, 3, 6, open: 0, needs_you: 0, submitted: 90 * 86_400),
      floor("Woodwork", 1, 1, 1, open: 0, needs_you: 0, submitted: 200 * 86_400)
    ]
    |> Enum.with_index(1)
    |> Enum.map(fn {floor, n} ->
      Map.update!(
        %{floor | id: "floor-#{n}", href: href.("floor-#{n}")},
        :lastSubmitted,
        &ago(&1, now)
      )
    end)
  end

  defp ago(nil, _now), do: nil
  defp ago(seconds, now), do: now |> DateTime.shift(second: -seconds) |> Moment.props(now)

  defp order(section, state, title, floor_name, opts) do
    %{
      id: nil,
      href: nil,
      title: title,
      floorName: floor_name,
      state: state,
      section: section,
      askCount: Keyword.get(opts, :asks, 0),
      approvalCount: Keyword.get(opts, :approvals, 0),
      created: opts[:created],
      ended: opts[:ended],
      spent: Money.format(opts[:spent] * @dollar),
      budget: Money.format(opts[:budget] * @dollar)
    }
  end

  defp floor(name, default_revision, revisions, stations, opts) do
    %{
      id: nil,
      href: nil,
      name: name,
      defaultRevision: default_revision,
      revisions: revisions,
      stations: stations,
      open: opts[:open],
      needsYou: opts[:needs_you],
      lastSubmitted: opts[:submitted]
    }
  end
end
