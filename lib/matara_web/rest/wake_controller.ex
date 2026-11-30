defmodule MataraWeb.Rest.WakeController do
  use MataraWeb, :controller

  alias Matara.Inbox
  alias Matara.Work.Approvals
  alias MataraWeb.Rest.Errors

  @keep_alive_ms 5_000

  defdelegate open_api_operation(action), to: MataraWeb.Rest.WakeOperations, as: :operation

  def wake(conn, %{"id" => id}) do
    scope = conn.assigns.current_scope

    case Inbox.subscribe(scope, id) do
      {:ok, order_id} ->
        try do
          open(conn, scope, order_id, id)
        after
          Inbox.unsubscribe(scope, order_id)
        end

      {:error, reason} ->
        Errors.context(conn, reason)
    end
  end

  defp open(conn, scope, order_id, id) do
    with {:ok, inbox, [state | frames]} <- Inbox.wake_snapshot(scope, id),
         {:ok, revision} <- Approvals.wake_revision(scope, id) do
      conn = conn |> put_resp_content_type("text/event-stream") |> send_chunked(200)

      case send_frames(conn, [state, approval_frame(revision) | frames], []) do
        {:ok, conn} -> stream(conn, scope, order_id, inbox, revision)
        {:error, _reason} -> conn
      end
    else
      {:error, reason} ->
        Errors.context(conn, reason)
    end
  end

  defp stream(conn, _scope, _order_id, %{terminal: terminal}, _revision)
       when not is_nil(terminal),
       do: conn

  defp stream(conn, scope, order_id, inbox, revision) do
    receive do
      {:history_changed, ^order_id} -> refresh(conn, scope, order_id, inbox, revision, [])
      :token_revoked -> conn
    after
      @keep_alive_ms -> refresh(conn, scope, order_id, inbox, revision, ": keep-alive\n\n")
    end
  end

  defp refresh(conn, scope, order_id, inbox, revision, comment) do
    with {:ok, next, frames} <- Inbox.wake_changes(scope, order_id, inbox),
         {:ok, latest} <- Approvals.wake_revision(scope, inbox.item_id),
         hints = for(true <- [latest > revision], do: approval_frame(latest)),
         {:ok, streamed} <- send_frames(conn, hints ++ frames, comment) do
      stream(streamed, scope, order_id, next, max(latest, revision))
    else
      _ -> conn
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
