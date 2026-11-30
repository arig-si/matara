defmodule MataraWeb.OrdersLive do
  use MataraWeb, :live_view

  alias Matara.{History, Work}
  alias MataraWeb.Components.{Card, Table}
  import MataraWeb.OrderComponents, only: [display_state: 1, state_label: 1]
  import MataraWeb.WorkComponents, only: [load_more: 1, state_bead: 1, usd: 1]

  @page_size 50
  @sections [
    {0, "needs-you", "Needs you"},
    {1, "other-open", "Other open"},
    {2, "ended", "Ended"}
  ]
  @unavailable "Work Orders unavailable"

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: History.subscribe_orders()

    {:ok, socket |> assign(page_title: "Work Orders", limit: @page_size) |> load()}
  end

  @impl true
  def handle_info(:orders_changed, socket), do: {:noreply, load(socket)}

  @impl true
  def handle_event("more", _params, socket) do
    socket =
      if socket.assigns.more?,
        do: socket |> update(:limit, &(&1 + @page_size)) |> load(),
        else: socket

    {:noreply, socket}
  end

  # Re-read the whole loaded prefix in one query. A change can move an order
  # across both section and page boundaries.
  defp load(socket) do
    %{current_scope: scope, limit: limit} = socket.assigns

    case Work.list_screen_orders(scope, limit) do
      {:ok, %{data: orders, more?: more?}} ->
        socket =
          if Phoenix.Flash.get(socket.assigns.flash, :error) == @unavailable,
            do: clear_flash(socket, :error),
            else: socket

        assign(socket, rows: table_rows(orders), more?: more?, now: DateTime.utc_now())

      {:error, _} ->
        socket
        |> assign(rows: nil, more?: false)
        |> put_flash(:error, @unavailable)
    end
  end

  defp table_rows(orders) do
    sections = Enum.group_by(orders, & &1.section)

    for {section, key, label} <- @sections,
        orders = Map.get(sections, section, []),
        orders != [],
        row <- [{key, label} | Enum.map(orders, &{&1.id, &1})],
        do: row
  end

  attr :row, :any, required: true
  attr :now, :any, required: true

  defp cells(%{row: label} = assigns) when is_binary(label) do
    ~H"""
    <th colspan="6" scope="row">{@row}</th>
    """
  end

  defp cells(%{row: order} = assigns) do
    assigns = assign(assigns, :state, display_state(order))

    ~H"""
    <td>
      <.link navigate={~p"/orders/#{@row.id}"} class="theme-link orders-link">{@row.title}</.link>
    </td>
    <td class="orders-floor">{@row.floor_name}</td>
    <td data-work-state={@state}>
      <span class={@row.section != 2 && "work-status"}>
        <.state_bead :if={@row.section != 2} state={@state} />
        {String.capitalize(state_label(@state))}
      </span>
      <div :if={@row.section == 0 && @row.question_count > 0} class="orders-questions">
        Needs you · {@row.question_count} {if @row.question_count == 1,
          do: "open Question",
          else: "open Questions"}
      </div>
      <div :if={@row.section == 0 && @row.approval_count > 0} class="orders-questions">
        Needs you · {@row.approval_count} {if @row.approval_count == 1,
          do: "approval waiting",
          else: "approvals waiting"}
      </div>
    </td>
    <td class="whitespace-nowrap">
      <.timestamp :if={@row.created_at} at={@row.created_at} now={@now} />
    </td>
    <td class="whitespace-nowrap">
      <.timestamp :if={@row.ended_at} at={@row.ended_at} now={@now} />
    </td>
    <td class="whitespace-nowrap text-right">{usd(@row.spent_nano)} / {usd(@row.budget_nano)}</td>
    """
  end

  attr :at, :any, required: true
  attr :now, :any, required: true

  defp timestamp(assigns) do
    assigns = assign(assigns, :exact, Calendar.strftime(assigns.at, "%Y-%m-%d %H:%M:%S UTC"))

    ~H"""
    <time class="orders-time" tabindex="0" datetime={DateTime.to_iso8601(@at)} aria-label={@exact}>
      {relative_time(@at, @now)}<span aria-hidden="true">{@exact}</span>
    </time>
    """
  end

  defp relative_time(at, now) do
    seconds = DateTime.diff(now, at)
    days = Date.diff(DateTime.to_date(now), DateTime.to_date(at))

    cond do
      seconds < 60 -> "Just now"
      days == 1 -> "Yesterday"
      days != 0 -> Calendar.strftime(at, "%b %-d, %Y")
      seconds < 3600 -> "#{div(seconds, 60)} min ago"
      true -> "#{div(seconds, 3600)} h ago"
    end
  end
end
