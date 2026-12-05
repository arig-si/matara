defmodule MataraWeb.Rest.WakeController do
  use MataraWeb, :controller

  alias Matara.{CrossContext, Inbox}
  alias Matara.Work.Approvals
  alias MataraWeb.Rest.Errors

  @keep_alive_ms 5_000
  @scope_refresh_ms 1_000

  defmodule State do
    @moduledoc false
    defstruct [:scope, :order_id, :item_id, :inbox, :revision]
  end

  defdelegate open_api_operation(action), to: MataraWeb.Rest.WakeOperations, as: :operation

  def wake(conn, %{"id" => id}) do
    scope = conn.assigns.current_scope

    case Inbox.subscribe(scope, id) do
      {:ok, order_id} ->
        {:ok, timer} = :timer.send_interval(@scope_refresh_ms, :refresh_scope)

        try do
          open(conn, %State{scope: scope, order_id: order_id, item_id: id})
        after
          :timer.cancel(timer)
          flush(:refresh_scope)
          Inbox.unsubscribe(scope, order_id)
        end

      {:error, reason} ->
        Errors.context(conn, reason)
    end
  end

  defp open(conn, %State{scope: scope, item_id: id} = state) do
    with {:ok, inbox, [first | frames]} <- Inbox.wake_snapshot(scope, id),
         {:ok, revision} <- Approvals.wake_revision(scope, id) do
      conn = conn |> put_resp_content_type("text/event-stream") |> send_chunked(200)

      case send_frames(conn, [first, approval_frame(revision) | frames], []) do
        {:ok, conn} -> stream(conn, %{state | inbox: inbox, revision: revision})
        {:error, _reason} -> conn
      end
    else
      {:error, reason} ->
        Errors.context(conn, reason)
    end
  end

  defp stream(conn, %State{inbox: %{terminal: terminal}}) when not is_nil(terminal), do: conn

  defp stream(conn, %State{order_id: order_id} = state) do
    receive do
      :refresh_scope ->
        flush(:refresh_scope)

        case CrossContext.refresh_scope(state.scope) do
          {:ok, scope} -> stream(conn, %{state | scope: scope})
          {:error, _reason} -> conn
        end

      {:history_changed, ^order_id} ->
        flush({:history_changed, order_id})
        refresh(conn, state, [])

      :token_revoked ->
        conn
    after
      @keep_alive_ms -> refresh(conn, state, ": keep-alive\n\n")
    end
  end

  defp refresh(conn, %State{scope: scope} = state, comment) do
    with {:ok, inbox, frames} <- Inbox.wake_changes(scope, state.order_id, state.inbox),
         {:ok, latest} <- Approvals.wake_revision(scope, state.item_id),
         hints = for(true <- [latest > state.revision], do: approval_frame(latest)),
         {:ok, conn} <- send_frames(conn, hints ++ frames, comment) do
      stream(conn, %{state | inbox: inbox, revision: max(latest, state.revision)})
    else
      _ -> conn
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
