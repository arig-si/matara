defmodule MataraWeb.WorkbenchProviderClient do
  @moduledoc false

  import ExUnit.Assertions

  alias Mint.HTTP1
  alias Mint.WebSocket

  defstruct [:conn, :ref, :websocket, frames: []]

  @path "/workbench-provider/v1/socket"
  @receive_timeout 5_000

  def connect(port, headers, opts \\ []) do
    {:ok, conn} = HTTP1.connect(:http, "127.0.0.1", port, mode: :passive)
    {:ok, conn, ref} = WebSocket.upgrade(:ws, conn, @path, headers, opts)
    {conn, responses} = receive_response(conn, ref, [])
    {:status, ^ref, status} = List.keyfind(responses, :status, 0)

    if status == 101 do
      {:headers, ^ref, response_headers} = List.keyfind(responses, :headers, 0)
      {:ok, conn, websocket} = WebSocket.new(conn, ref, status, response_headers)
      {:ok, %__MODULE__{conn: conn, ref: ref, websocket: websocket}}
    else
      {:error, status}
    end
  end

  def send_frame(%__MODULE__{} = client, frame) do
    {:ok, websocket, data} = WebSocket.encode(client.websocket, frame)
    {:ok, conn} = WebSocket.stream_request_body(client.conn, client.ref, data)
    %{client | conn: conn, websocket: websocket}
  end

  def send_text(client, text), do: send_frame(client, {:text, text})

  def send_message(client, message), do: send_text(client, JSON.encode!(message))

  def receive_frame(%__MODULE__{frames: [frame | frames]} = client),
    do: {frame, %{client | frames: frames}}

  def receive_frame(%__MODULE__{ref: ref} = client) do
    {:ok, conn, responses} = WebSocket.recv(client.conn, 0, @receive_timeout)

    {websocket, frames} =
      Enum.reduce(responses, {client.websocket, []}, fn {:data, ^ref, data}, {websocket, acc} ->
        {:ok, websocket, frames} = WebSocket.decode(websocket, data)
        {websocket, acc ++ frames}
      end)

    receive_frame(%{client | conn: conn, websocket: websocket, frames: frames})
  end

  def receive_message(client) do
    {{:text, text}, client} = receive_frame(client)
    {JSON.decode!(text), client}
  end

  def assert_closed(client, code) do
    assert {{:close, ^code, _reason}, client} = receive_frame(client)
    client
  end

  defp receive_response(conn, ref, responses) do
    {:ok, conn, received} = HTTP1.recv(conn, 0, @receive_timeout)
    responses = responses ++ received

    if List.keymember?(responses, :done, 0),
      do: {conn, responses},
      else: receive_response(conn, ref, responses)
  end
end
