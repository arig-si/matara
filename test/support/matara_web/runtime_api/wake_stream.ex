defmodule MataraWeb.RuntimeApi.WakeStream do
  @moduledoc false

  import ExUnit.Assertions
  import ExUnit.Callbacks, only: [start_supervised!: 1]

  @doc "Serves the endpoint over HTTP and returns the Runner's wake URL and headers."
  def wake_url(runner_token) do
    server = start_supervised!({Bandit, plug: MataraWeb.Endpoint, port: 0, startup_log: false})
    {:ok, {_address, port}} = ThousandIsland.listener_info(server)

    {"http://127.0.0.1:#{port}/runtime/v1/runner/wake",
     [authorization: "Bearer #{runner_token}", accept: "text/event-stream"]}
  end

  def frame(name, data), do: "event: #{name}\ndata: #{JSON.encode!(data)}\n\n"

  def await_frames(stream, expected, buffer \\ "") do
    assert [{:data, bytes}] = next_chunk(stream)
    received = buffer <> bytes
    assert String.starts_with?(expected, received)
    if received != expected, do: await_frames(stream, expected, received)
  end

  def next_approval_revision(stream) do
    assert [{:data, <<"event: approval_changed\ndata: ", json::binary>>}] = next_chunk(stream)
    assert %{"revision" => revision} = JSON.decode!(String.trim(json))
    revision
  end

  def next_chunk(%{body: %{ref: ref}} = stream) do
    assert_receive {^ref, _} = message, 2_000
    assert {:ok, chunks} = Req.parse_message(stream, message)
    chunks
  end
end
