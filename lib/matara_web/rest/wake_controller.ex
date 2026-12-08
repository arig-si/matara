defmodule MataraWeb.Rest.WakeController do
  use MataraWeb, :controller

  alias Matara.CrossContext
  alias Matara.Access.Tokens
  alias Matara.Work.Evented
  alias MataraWeb.Rest.Errors

  @keep_alive_ms 5_000
  @scope_refresh_ms 1_000

  defmodule State do
    @moduledoc false
    defstruct [:scope, :item_id, :wake, :revision]
  end

  defdelegate open_api_operation(action), to: MataraWeb.Rest.WakeOperations, as: :operation

  def wake(conn, %{"id" => id}) do
    scope = conn.assigns.current_scope

    with :ok <- Evented.subscribe_inbox(scope, id),
         {:ok, %{work_order_id: work_order_id}} <- Evented.get_runner_wake(scope, id),
         :ok <- Evented.subscribe_history(scope, work_order_id),
         :ok <- Tokens.subscribe(scope.token_id) do
      {:ok, timer} = :timer.send_interval(@scope_refresh_ms, :refresh_scope)

      try do
        open(conn, %State{scope: scope, item_id: id})
      after
        :timer.cancel(timer)
        flush(:refresh_scope)
        Evented.unsubscribe_inbox(id)
        Evented.unsubscribe_history(work_order_id)
        Tokens.unsubscribe(scope.token_id)
      end
    else
      {:error, reason} -> Errors.context(conn, reason)
    end
  end

  defp open(conn, %State{scope: scope, item_id: id} = state) do
    with {:ok, wake} <- Evented.get_runner_wake(scope, id) do
      revision = approval_revision(scope, id)
      conn = conn |> put_resp_content_type("text/event-stream") |> send_chunked(200)
      [first | frames] = frames(nil, wake)

      case send_frames(conn, [first, approval_frame(revision) | frames], []) do
        {:ok, conn} -> stream(conn, %{state | wake: wake, revision: revision})
        {:error, _reason} -> conn
      end
    else
      {:error, reason} -> Errors.context(conn, reason)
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
    with {:ok, wake} <- Evented.get_runner_wake(scope, state.item_id),
         latest = approval_revision(scope, state.item_id),
         hints = for(true <- [latest > state.revision], do: approval_frame(latest)),
         {:ok, conn} <- send_frames(conn, hints ++ frames(state.wake, wake), comment) do
      stream(conn, %{state | wake: wake, revision: max(latest, state.revision)})
    else
      _ -> conn
    end
  end

  defp approval_revision(scope, id) do
    case Evented.approval_revision(scope, id) do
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

    ended = for true <- [wake.ended], do: {wake.state, %{state: wake.state}}

    state ++ pending ++ ended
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
