defmodule MataraWeb.MomentTest do
  use ExUnit.Case, async: true

  alias MataraWeb.Moment

  @now ~U[2026-03-10 12:00:00Z]

  test "words a time relative to now, with the exact time beside it" do
    assert Enum.map([30, 120, 7200, 86_400, 9 * 86_400], fn seconds ->
             Moment.relative(DateTime.shift(@now, second: -seconds), @now)
           end) == ["Just now", "2 min ago", "2 h ago", "Yesterday", "Mar 1, 2026"]

    assert Moment.props(@now, @now) == %{
             datetime: "2026-03-10T12:00:00Z",
             label: "Just now",
             exact: "2026-03-10 12:00:00 UTC"
           }

    assert Moment.props(nil, @now) == nil
  end
end
