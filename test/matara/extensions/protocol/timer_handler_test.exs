defmodule Matara.Extensions.Protocol.TimerHandlerTest do
  use Matara.DataCase, async: true

  alias Matara.Extensions.Protocol.TimerHandler

  @identifier "com.example.timers"

  test "distinguishes invalid params from an unknown timer" do
    invalid = {:error, -32_602, "Invalid params"}
    assert TimerHandler.handle_request(@identifier, "timer/create", %{}) == invalid
    assert TimerHandler.handle_request(@identifier, "timer/cancel", %{}) == invalid
    assert TimerHandler.handle_request(@identifier, "timer/cancel", %{"timerId" => 1}) == invalid

    assert {:error, -32_013, "Unknown timer"} =
             TimerHandler.handle_request(@identifier, "timer/cancel", %{"timerId" => "bad"})
  end

  test "answers Internal error when the Extension is no longer registered" do
    params = %{"at" => "2099-01-01T12:00:00Z", "payload" => %{}}

    assert {:error, -32_603, "Internal error"} =
             TimerHandler.handle_request(@identifier, "timer/create", params)
  end
end
