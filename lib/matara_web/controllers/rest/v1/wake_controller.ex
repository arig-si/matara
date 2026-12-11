defmodule MataraWeb.Rest.V1.WakeController do
  use MataraWeb, :controller

  import MataraWeb.Rest.Schemas, only: [ref: 1]

  alias Matara.Access.Tokens
  alias Matara.CrossContext
  alias Matara.Runtime
  alias Matara.Work
  alias MataraWeb.Rest.Errors
  alias MataraWeb.Rest.Schemas
  alias OpenApiSpex.Operation
  alias OpenApiSpex.Schema

  @keep_alive_ms 5_000
  @scope_refresh_ms 1_000

  defmodule State do
    @moduledoc false
    defstruct [:scope, :item_id, :wake, :revision]
  end

  def show(conn, %{"id" => id}) do
    scope = conn.assigns.current_scope

    with :ok <- Work.subscribe_inbox(scope, id),
         {:ok, %{work_order_id: work_order_id}} <- Runtime.get_runner_wake(scope, id),
         :ok <- CrossContext.subscribe_history(scope, work_order_id),
         :ok <- Tokens.subscribe(scope.token_id) do
      {:ok, timer} = :timer.send_interval(@scope_refresh_ms, :refresh_scope)

      try do
        open(conn, %State{scope: scope, item_id: id})
      after
        :timer.cancel(timer)
        flush(:refresh_scope)
        Work.unsubscribe_inbox(id)
        CrossContext.unsubscribe_history(work_order_id)
        Tokens.unsubscribe(scope.token_id)
      end
    else
      {:error, reason} -> Errors.context(conn, reason)
    end
  end

  def open_api_operation(:show) do
    %Operation{
      operationId: "wake",
      summary: "Stream Work Item wakes",
      description: """
      Requires the runner bearer for this item. Each connection starts with a state
      snapshot followed by `approval_changed`, which carries `{"revision":n}`.
      The revision is the latest answer or closure History sequence for the item,
      or zero, and later increases produce another hint. Each SSE event has one
      JSON data line. State changes carry `{"state":"<state>"}`. The `inbox` event
      carries `{"pending":n}` when the count changes to a positive integer, including on
      connection. `accepted` and `cancelled` carry their state and end the stream.
      A keep-alive comment is sent after five seconds without a History notification.
      """,
      parameters: [Operation.parameter(:id, :path, Schemas.id(), "Work Item ID", required: true)],
      responses: %{
        200 =>
          Operation.response("Wake stream", "text/event-stream", %Schema{
            type: :string,
            example:
              ~s(event: state\ndata: {"state":"in_work"}\n\nevent: approval_changed\ndata: {"revision":0}\n\nevent: inbox\ndata: {"pending":1}\n\n)
          }),
        401 => Operation.response("Authentication required", "application/json", ref("Error")),
        403 => Operation.response("Runner token required", "application/json", ref("Error")),
        404 => Operation.response("Item not found", "application/json", ref("Error"))
      }
    }
  end

  defp open(conn, %State{scope: scope, item_id: id} = state) do
    case Runtime.get_runner_wake(scope, id) do
      {:ok, wake} ->
        revision = approval_revision(scope, id)
        conn = conn |> put_resp_content_type("text/event-stream") |> send_chunked(200)
        [first | frames] = frames(nil, wake)

        case send_frames(conn, [first, approval_frame(revision) | frames], []) do
          {:ok, conn} -> stream(conn, %{state | wake: wake, revision: revision})
          {:error, _reason} -> conn
        end

      {:error, reason} ->
        Errors.context(conn, reason)
    end
  end

  defp stream(conn, %State{wake: %{ended: true}}), do: conn

  defp stream(conn, %State{item_id: id} = state) do
    receive do
      :refresh_scope ->
        flush(:refresh_scope)

        case CrossContext.refresh_scope(state.scope) do
          {:ok, scope} -> stream(conn, %{state | scope: scope})
          {:error, _reason} -> conn
        end

      {:work_item_inbox, ^id, _message} ->
        flush_inbox(id)
        refresh(conn, state, [])

      {:work_order_history, _work_order_id} ->
        refresh(conn, state, [])

      :token_revoked ->
        conn
    after
      @keep_alive_ms -> refresh(conn, state, ": keep-alive\n\n")
    end
  end

  defp refresh(conn, %State{scope: scope} = state, comment) do
    with {:ok, wake} <- Runtime.get_runner_wake(scope, state.item_id),
         latest = approval_revision(scope, state.item_id),
         hints = for(true <- [latest > state.revision], do: approval_frame(latest)),
         {:ok, conn} <- send_frames(conn, hints ++ frames(state.wake, wake), comment) do
      stream(conn, %{state | wake: wake, revision: max(latest, state.revision)})
    else
      _ -> conn
    end
  end

  defp approval_revision(scope, id) do
    case Runtime.approval_revision(scope, id) do
      {:ok, revision} -> revision
      {:error, _reason} -> 0
    end
  end

  defp frames(before, wake) do
    state =
      for true <- [before == nil or before.state != wake.state],
          do: {"state", %{state: wake.state}}

    pending =
      for true <- [(before == nil or before.unread != wake.unread) and wake.unread > 0],
          do: {"inbox", %{pending: wake.unread}}

    wanted =
      for true <- [wake.wanted != nil and (before == nil or before.wanted != wake.wanted)],
          do: {"wanted", wake.wanted}

    ended = for true <- [wake.ended], do: {wake.state, %{state: wake.state}}

    state ++ wanted ++ pending ++ ended
  end

  defp flush_inbox(id) do
    receive do
      {:work_item_inbox, ^id, _message} -> flush_inbox(id)
    after
      0 -> :ok
    end
  end

  defp flush(message) do
    receive do
      ^message -> flush(message)
    after
      0 -> :ok
    end
  end

  defp approval_frame(revision), do: {"approval_changed", %{revision: revision}}

  defp send_frames(conn, [], []), do: {:ok, conn}

  defp send_frames(conn, frames, comment) do
    events =
      Enum.map(frames, fn {name, data} ->
        ["event: ", name, "\ndata: ", JSON.encode!(data), "\n\n"]
      end)

    chunk(conn, [events, comment])
  end
end
