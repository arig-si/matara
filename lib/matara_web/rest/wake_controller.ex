defmodule MataraWeb.Rest.WakeController do
  use MataraWeb, :controller

  alias Matara.Inbox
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
    case Inbox.wake_snapshot(scope, id) do
      {:ok, inbox, frames} ->
        conn = conn |> put_resp_content_type("text/event-stream") |> send_chunked(200)

        case send_frames(conn, frames, []) do
          {:ok, conn} -> stream(conn, scope, order_id, inbox)
          {:error, _reason} -> conn
        end

      {:error, reason} ->
        Errors.context(conn, reason)
    end
  end

  defp stream(conn, _scope, _order_id, %{terminal: terminal}) when not is_nil(terminal),
    do: conn

  defp stream(conn, scope, order_id, inbox) do
    receive do
      {:history_changed, ^order_id} -> refresh(conn, scope, order_id, inbox, [])
      :token_revoked -> conn
    after
      @keep_alive_ms -> refresh(conn, scope, order_id, inbox, ": keep-alive\n\n")
    end
  end

  defp refresh(conn, scope, order_id, inbox, comment) do
    with {:ok, next, frames} <- Inbox.wake_changes(scope, order_id, inbox),
         {:ok, streamed} <- send_frames(conn, frames, comment) do
      stream(streamed, scope, order_id, next)
    else
      _ -> conn
    end
  end

  defp send_frames(conn, [], []), do: {:ok, conn}

  defp send_frames(conn, frames, comment) do
    events =
      Enum.map(frames, fn {name, data} ->
        ["event: ", name, "\ndata: ", JSON.encode!(data), "\n\n"]
      end)

    chunk(conn, [events, comment])
  end
end
