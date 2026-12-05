defmodule MataraWeb.OrderLive do
  use MataraWeb, :live_view

  alias Matara.{CrossContext, History, Money, Repo, Work}
  alias Matara.Floors.Floor
  alias Matara.Revisions.{Revision, Station, StationGroup}
  alias Matara.Page
  alias Matara.Access.Scope
  alias Matara.Accounts.User
  alias MataraWeb.Components.{Button, Card, Dialog, Dropdown, Table, TextareaField}
  alias MataraWeb.Components.Headless.Meter
  alias MataraWeb.{OrderNotFoundError, PageRange}
  alias MDEx.Document
  import Matara.Input, only: [parse_uuid: 1]
  import Matara.Work, only: [visible_items: 1]
  import Ecto.Query
  import MataraWeb.OrderComponents

  import MataraWeb.WorkComponents,
    only: [load_more: 1, state_bead: 1, station_name: 2, usd: 1, visible_hold?: 1]

  @collections %{
    "items" => :items,
    "asks" => :asks,
    "approval_requests" => :approval_requests,
    "history" => :history
  }

  @customer_actions ~w(amend accept reject cancel change_budget change_profile retry)
  @preview_geometry %{
    "commitment_geometry" => :commitment_preview,
    "request_geometry" => :request_preview
  }

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    scope = socket.assigns.current_scope

    with {:ok, id} <- parse_uuid(id),
         {:ok, order} <- Work.get_order(scope, id),
         :ok <- subscribe(socket, scope, id),
         {:ok, socket} <-
           socket
           |> assign(
             order_id: id,
             topology: topology(order),
             submitter: Repo.get!(User, order.submitted_by.id).email,
             selected_action: nil,
             ranges: %{},
             answer_forms: %{},
             ask_status: nil
           )
           |> stream_configure(:history, dom_id: &"event-#{&1.seq}")
           |> stream_configure(:items, dom_id: &"item-#{&1.id}")
           |> load() do
      {:ok, socket}
    else
      _ -> raise OrderNotFoundError
    end
  end

  @impl true
  def handle_params(params, uri, socket) do
    query =
      (URI.parse(uri).query || "")
      |> URI.query_decoder()
      |> Enum.reject(fn {key, _value} -> key in ["commitment", "request"] end)

    path = ~p"/orders/#{socket.assigns.order_id}"
    close_path = if query == [], do: path, else: path <> "?" <> URI.encode_query(query)

    open_dialog =
      cond do
        params["commitment"] == "open" -> :commitment
        params["request"] == "open" -> :request
        true -> nil
      end

    {:noreply,
     assign(socket,
       open_dialog: open_dialog,
       commitment_open_path: path <> "?" <> URI.encode_query(query ++ [{"commitment", "open"}]),
       request_open_path: path <> "?" <> URI.encode_query(query ++ [{"request", "open"}]),
       dialog_close_path: close_path
     )}
  end

  @impl true
  def handle_info({kind, id}, %{assigns: %{order_id: id}} = socket)
      when kind in [:history_changed, :heartbeat_changed] do
    {:noreply, reload(socket)}
  end

  def handle_info({kind, _other_id}, socket) when kind in [:history_changed, :heartbeat_changed],
    do: {:noreply, socket}

  @impl true
  def handle_event(
        event,
        %{"revision" => revision, "overflow" => overflow},
        socket
      )
      when is_map_key(@preview_geometry, event) and is_boolean(overflow) do
    key = Map.fetch!(@preview_geometry, event)

    case socket.assigns[key] do
      %{revision: ^revision, text: text} = preview when is_binary(text) ->
        {:noreply, assign(socket, key, %{preview | overflow?: overflow})}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("more", %{"collection" => name}, socket)
      when is_map_key(@collections, name) do
    {:noreply, reload(socket, @collections[name])}
  end

  def handle_event("draft_answer", %{"ask_id" => id, "answer" => answer}, socket)
      when is_binary(answer) do
    with {:ok, id} <- parse_uuid(id),
         true <- Map.has_key?(socket.assigns.answer_forms, id) do
      {:noreply, put_answer_form(socket, id, answer)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("answer_ask", %{"ask_id" => id, "answer" => answer}, socket)
      when is_binary(answer) do
    socket = assign(socket, :ask_status, nil)

    with {:ok, id} <- parse_uuid(id),
         true <- addressed_ask?(socket, id) do
      {:noreply, send_answer(socket, id, answer)}
    else
      _ ->
        {:noreply, announce(socket, :error, "This Ask is unavailable for an answer")}
    end
  end

  def handle_event(
        "answer_approval_request",
        %{"approval_request_id" => id, "action" => action},
        socket
      )
      when is_binary(action) do
    %{current_scope: scope, ranges: ranges} = socket.assigns

    result =
      if Enum.any?(ranges.approval_requests.data, &(&1.id == id)) do
        Work.answer_approval_request(scope, id, %{"action" => action})
      else
        {:error, :not_found}
      end

    socket =
      case result do
        {:ok, _request} ->
          put_flash(socket, :info, "Approval request answered")

        {:error, {:rule, message}} ->
          put_flash(socket, :error, message)

        {:error, _reason} ->
          put_flash(socket, :error, "This approval request could not be answered")
      end

    {:noreply, reload(socket)}
  end

  def handle_event("choose_action", %{"action" => action}, socket) when action != "accept" do
    {primary, secondary} = socket.assigns.actions

    if choice = Enum.find([primary | secondary], &match?({^action, _}, &1)) do
      {:noreply, assign(socket, :selected_action, choice)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("close_action", _params, socket),
    do: {:noreply, assign(socket, :selected_action, nil)}

  def handle_event("work_action", %{"action" => action} = params, socket)
      when action in @customer_actions do
    %{current_scope: scope, order: order} = socket.assigns

    with {:ok, attrs} <- params |> Map.delete("action") |> action_attrs(action),
         {:ok, _item} <- Work.act(scope, order.root_item_id, action, attrs) do
      {:noreply,
       socket
       |> assign(:selected_action, nil)
       |> put_flash(:info, "Work Item updated")
       |> reload()}
    else
      {:error, %Ecto.Changeset{errors: [{field, error} | _]}} ->
        label =
          if field == :delta_nano, do: "Change in dollars", else: Phoenix.Naming.humanize(field)

        message = MataraWeb.CoreComponents.translate_error(error)
        {:noreply, put_flash(socket, :error, "#{label} #{message}")}

      {:error, message} when is_binary(message) ->
        {:noreply, put_flash(socket, :error, message)}

      {:error, _reason} ->
        {:noreply, socket |> put_flash(:error, "This action is unavailable") |> reload()}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp action_attrs(attrs, "change_budget") do
    with {:ok, delta} <- Money.parse(attrs["delta_dollars"], "Change", :signed) do
      {:ok, %{"delta_nano" => delta}}
    end
  end

  defp action_attrs(%{"edit_acceptance" => "true"} = attrs, "amend"),
    do: {:ok, Map.delete(attrs, "edit_acceptance")}

  defp action_attrs(attrs, "amend"),
    do: {:ok, Map.drop(attrs, ["edit_acceptance", "acceptance"])}

  defp action_attrs(attrs, _action), do: {:ok, attrs}

  defp customer_actions(item, scope) do
    if Scope.member?(scope) and not Work.item_final?(item) do
      primary =
        cond do
          item.state == "in_review" -> {"accept", "Accept"}
          item.state == "paused" -> {"change_budget", "Resume"}
          visible_hold?(item) -> {"retry", "Retry"}
          true -> nil
        end

      secondary =
        Enum.reject(
          [
            item.state == "in_review" && {"reject", "Reject"},
            item.state in ["pushed_back", "in_work", "paused"] && {"amend", "Amend"},
            item.state != "paused" && {"change_budget", "Change budget"},
            {"change_profile", "Change profile"},
            {"cancel", "Cancel"}
          ],
          &(&1 == false)
        )

      {primary, secondary}
    else
      {nil, []}
    end
  end

  defp subscribe(socket, scope, id) do
    if connected?(socket) do
      with :ok <- History.subscribe(scope, id), do: Work.subscribe_order_heartbeats(id)
    else
      :ok
    end
  end

  defp reload(socket, more \\ nil) do
    case load(socket, more) do
      {:ok, socket} ->
        socket

      {:error, _reason} ->
        socket
        |> put_flash(:error, "Work Order unavailable")
        |> push_navigate(to: ~p"/orders")
    end
  end

  defp load(socket, more \\ nil) do
    %{current_scope: scope, order_id: id, ranges: previous, answer_forms: forms} = socket.assigns
    read = fn key, fetch -> PageRange.load(previous[key], key == more, fetch) end

    with {:ok, order} <- CrossContext.get_order(scope, id),
         {:ok, root} <- Work.get_item(scope, order.root_item_id),
         {:ok, items} <- read.(:items, &CrossContext.list_items(scope, id, &1)),
         {:ok, answerable} <-
           Work.filter_asks(scope, id, %{"state" => "open", "addressed_to" => "me"}),
         {:ok, asks} <- read.(:asks, &read_asks(answerable, &1)),
         {:ok, approval_requests} <-
           read.(:approval_requests, fn params ->
             Work.list_approval_requests(scope, Map.put(params, "work_order_id", id))
           end),
         {:ok, history} <- read.(:history, &read_history(scope, id, &1)) do
      forms =
        Map.new(asks.data, fn q ->
          {q.id, Map.get_lazy(forms, q.id, fn -> answer_form(q.id, "", []) end)}
        end)

      by_parent =
        Enum.group_by(items.data, & &1.parent_id, fn item ->
          if item.id == root.id, do: Map.put(item, :request, root.request), else: item
        end)

      rows = %{items | data: item_rows(by_parent, nil, 0, socket.assigns.topology.names)}
      history = describe_history(scope, history, order, socket.assigns.topology)
      {primary, secondary} = actions = customer_actions(root, scope)
      selected = Enum.find([primary | secondary], &(&1 == socket.assigns.selected_action))
      station_states = station_states(scope, id)

      socket =
        socket
        |> update_preview(:commitment_preview, root.commitment)
        |> update_preview(:request_preview, root.request)
        |> assign(
          current_scope: scope,
          order: order,
          page_title: order.title,
          root_item: root,
          state_changed_at: Enum.find_value(by_parent[nil] || [], & &1.state_changed_at),
          actions: actions,
          selected_action: selected,
          ask_counts: ask_counts(scope, answerable),
          answer_forms: forms,
          station_states: station_states,
          item_counts:
            station_states
            |> Map.values()
            |> List.flatten()
            |> Enum.reduce(%{}, fn {state, count}, acc ->
              Map.update(acc, state, count, &(&1 + count))
            end),
          ranges: %{
            items: items,
            asks: asks,
            approval_requests: approval_requests,
            history: history
          },
          item_rows: rows
        )
        |> PageRange.stream_rows(:items, socket.assigns[:item_rows], rows, & &1.id)
        |> PageRange.stream_rows(:history, previous[:history], history, & &1.seq)

      {:ok, socket}
    end
  end

  defp update_preview(socket, key, source) do
    case socket.assigns[key] do
      %{source: ^source} ->
        socket

      _ ->
        assign(socket, key, %{
          source: source,
          text: preview_text(key, source),
          revision: Integer.to_string(System.unique_integer([:positive])),
          overflow?: false
        })
    end
  end

  defp preview_text(:commitment_preview, source),
    do: if(String.trim(source || "") != "", do: source)

  defp preview_text(:request_preview, ""), do: nil
  defp preview_text(:request_preview, source), do: source

  defp render_markdown(nil), do: nil

  defp render_markdown(text) do
    MDEx.new(
      markdown: text,
      extension: [table: true],
      render: [unsafe: false, escape: true, hardbreaks: true],
      syntax_highlight: nil,
      sanitize: Document.default_sanitize_options()
    )
    |> Document.append_steps(
      demote_headings: fn doc ->
        Document.update_nodes(doc, MDEx.Heading, &%{&1 | level: min(&1.level + 2, 6)})
      end
    )
    |> MDEx.to_html()
    |> case do
      {:ok, html} -> Phoenix.HTML.raw(html)
      {:error, _reason} -> text
    end
  end

  defp read_asks(query, params) do
    from(q in query,
      select: %{
        id: q.id,
        asking_station_id: q.asking_station_id,
        text: q.text,
        asked_at: type(fragment("uuid_extract_timestamp(?)", q.id), :utc_datetime_usec)
      }
    )
    |> Page.paginate(:id, params, &Function.identity/1)
  end

  defp read_history(scope, id, params) do
    params = %{"before" => params["after"] && to_string(params["after"])}

    with {:ok, page} <- History.list_screen_events(scope, id, params),
         do: {:ok, %{data: page.data, next_after: page.next_before}}
  end

  # The revision is frozen on submission. Read just the fields the map needs once per mount.
  defp topology(order) do
    floor =
      Repo.one!(
        # Names the Floor of an existing Work Order, so it reads Floor unfiltered.
        from f in Floor,
          join: r in Revision,
          on: r.floor_id == f.id,
          where: r.id == ^order.revision_id,
          select: %{id: f.id, name: f.name, revision: r.number}
      )

    groups =
      Repo.all(
        from g in StationGroup,
          where: g.revision_id == ^order.revision_id,
          order_by: [g.position, g.name, g.id],
          select: map(g, [:id, :parent_group_id, :root_station_id, :name])
      )

    stations =
      Repo.all(
        from s in Station,
          where: s.revision_id == ^order.revision_id,
          order_by: [s.position, s.name, s.id],
          select: %{
            id: s.id,
            group_id: s.group_id,
            name: coalesce(fragment("nullif(?, '')", s.title), s.name)
          }
      )

    %{
      floor: floor,
      groups: Enum.group_by(groups, & &1.parent_group_id),
      stations: Enum.group_by(stations, & &1.group_id),
      names: Map.new(stations, &{&1.id, &1.name})
    }
  end

  # The table is paginated. Counts and beads summarize the entire order.
  defp station_states(scope, id) do
    from(i in visible_items(scope),
      where: i.order_id == ^id,
      group_by: [i.station_id, i.state, not is_nil(i.held_kind)],
      select:
        {%{station_id: i.station_id, state: i.state, held_kind: not is_nil(i.held_kind)}, count()}
    )
    |> Repo.all()
    |> Enum.group_by(fn {item, _count} -> item.station_id end, fn {item, count} ->
      {display_state(%{item | held_kind: if(item.held_kind, do: "held")}), count}
    end)
  end

  defp ask_counts(scope, query) do
    Repo.all(
      from q in query,
        join: i in ^visible_items(scope),
        on: i.id == q.item_id,
        group_by: i.station_id,
        select: {i.station_id, count()}
    )
    |> Map.new()
  end

  defp item_rows(by_parent, parent_id, depth, names) do
    by_parent
    |> append_rows(Map.get(by_parent, parent_id, []), depth, names, [])
    |> Enum.reverse()
  end

  defp append_rows(by_parent, items, depth, names, rows) do
    Enum.reduce(items, rows, fn item, acc ->
      customer =
        if item.customer_station_id,
          do: station_name(names, item.customer_station_id),
          else: "you"

      row =
        Map.merge(item, %{depth: depth, from: station_name(names, item.station_id), to: customer})

      append_rows(by_parent, Map.get(by_parent, item.id, []), depth + 1, names, [row | acc])
    end)
  end

  defp describe_history(scope, history, order, topology) do
    ids = Enum.map(history.data, & &1.work_item_id)

    names =
      Repo.all(
        from i in visible_items(scope),
          where: i.order_id == ^order.id and i.id in ^ids,
          select: {i.id, i.title}
      )
      |> Map.new()

    events =
      Enum.map(history.data, fn event ->
        destination =
          case event.kind do
            "submitted" ->
              topology.floor.name

            kind when kind in ["created", "returned", "rejected"] ->
              topology.names[event.target_station_id]

            _ ->
              nil
          end

        Map.merge(event, %{item_title: names[event.work_item_id], destination: destination})
      end)

    %{history | data: events}
  end

  defp addressed_ask?(socket, id) do
    %{current_scope: scope, order_id: order_id} = socket.assigns

    case Work.fetch_visible_ask(scope, id) do
      {:ok, {ask, %{order_id: ^order_id}}} -> Work.ask_addressed_to?(ask, scope)
      _ -> false
    end
  end

  defp send_answer(socket, id, answer) do
    case Work.answer_ask(socket.assigns.current_scope, id, %{"answer" => answer}) do
      {:ok, _ask} ->
        socket |> reload() |> announce(:success, "Answer sent")

      {:error, %Ecto.Changeset{errors: errors}} ->
        put_answer_form(socket, id, answer, errors)

      {:error, {:rule, message}} ->
        socket |> reload() |> announce(:error, message)

      {:error, _reason} ->
        socket |> reload() |> announce(:error, "The answer could not be sent")
    end
  end

  defp put_answer_form(socket, id, answer, errors \\ []) do
    form = answer_form(id, answer, errors)
    assign(socket, :answer_forms, Map.put(socket.assigns.answer_forms, id, form))
  end

  defp answer_form(id, answer, errors) do
    to_form(%{"answer" => answer}, id: "ask-#{id}", errors: errors, action: :validate)
  end

  defp announce(socket, kind, message) do
    status = %{
      id: "answer-status-#{System.unique_integer([:positive])}",
      kind: kind,
      text: message
    }

    assign(socket, :ask_status, status)
  end
end
