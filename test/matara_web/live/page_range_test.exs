defmodule MataraWeb.PageRangeTest do
  use ExUnit.Case, async: true

  alias MataraWeb.PageRange
  alias Phoenix.LiveView.{Lifecycle, Socket}

  test "late-visible rows go before later IDs without replacing existing DOM rows" do
    first = %{id: 55, spend: 0}
    late = %{id: 56, spend: 1}
    later = %{id: 57, spend: 2}
    updated = %{later | spend: 3}
    tail = %{id: 58, spend: 0}
    previous = %{data: [first, later]}
    current = %{data: [first, late, updated, tail]}

    socket = %Socket{private: %{lifecycle: %Lifecycle{}, live_temp: %{}}}
    socket = Phoenix.LiveView.stream(socket, :orders, [])
    socket = PageRange.stream_rows(socket, :orders, previous, current, & &1.id)

    assert [
             {"orders-58", 3, ^tail, nil, false},
             {"orders-57", -1, ^updated, nil, true},
             {"orders-56", 1, ^late, nil, false}
           ] = socket.assigns.streams.orders.inserts

    assert socket.assigns.streams.orders.deletes == []
    refute socket.assigns.streams.orders.reset?
  end
end
