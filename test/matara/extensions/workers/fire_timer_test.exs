defmodule Matara.Extensions.Workers.FireTimerTest do
  use Matara.DataCase, async: false
  use Oban.Testing, repo: Matara.Repo

  import ExUnit.CaptureLog

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Extensions
  alias Matara.Extensions.Supervisor, as: ExtensionsSupervisor
  alias Matara.Extensions.Workers.FireTimer
  alias MataraWeb.ScriptedExtension

  @identifier "com.example.alarm"
  @args %{
    identifier: @identifier,
    timer_id: "tmr_01kd5qrfm4f8ksy2ay7x1c9v3h",
    at: "2026-12-23T15:20:00Z",
    payload: ~s({"workbenchId":"wb_1"})
  }

  defp connected(_context) do
    url = ScriptedExtension.start!()
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    {:ok, _registered} = Extensions.register(owner, @identifier, %{"websocket_url" => url})
    Extensions.subscribe_to_faults()
    start_supervised!({ExtensionsSupervisor, callers: [self()]})
    assert_receive {:extension_connected, socket}, 2_000
    assert_receive {:from_matara, ^socket, %{"method" => "initialize"} = request}, 2_000
    ScriptedExtension.answer_initialize(socket, request)
    assert_healthy()
    %{socket: socket}
  end

  defp assert_healthy do
    assert_receive {:extension_faults, faults}, 2_000
    if faults != [], do: assert_healthy()
  end

  defp answer_fired(socket, answer) do
    task = Task.async(fn -> perform_job(FireTimer, @args) end)
    assert_receive {:from_matara, ^socket, %{"method" => "timer/fired"} = request}, 2_000
    message = Map.merge(%{"jsonrpc" => "2.0", "id" => request["id"]}, answer)
    ScriptedExtension.push(socket, message)
    {request["params"], Task.await(task)}
  end

  describe "with the Extension connected" do
    setup :connected

    test "sends timer/fired with the payload as it was", %{socket: socket} do
      assert {params, :ok} = answer_fired(socket, %{"result" => %{}})

      assert params == %{
               "timerId" => @args.timer_id,
               "at" => @args.at,
               "payload" => %{"workbenchId" => "wb_1"}
             }
    end

    test "fails on an error answer, to be sent again", %{socket: socket} do
      error = %{"error" => %{"code" => -32_603, "message" => "Internal error"}}

      assert {_params, {:error, %JSONRPC.Error{code: -32_603}}} = answer_fired(socket, error)
    end

    test "takes timer/create from the Extension", %{socket: socket} do
      ScriptedExtension.push(socket, %{
        "jsonrpc" => "2.0",
        "id" => 7,
        "method" => "timer/create",
        "params" => %{"at" => "2099-01-01T12:00:00Z", "payload" => %{}}
      })

      assert_receive {:from_matara, ^socket, %{"id" => 7, "result" => result}}, 2_000
      assert %{"timerId" => "tmr_" <> _} = result
    end
  end

  test "is sent again each minute for an hour, then dropped and logged" do
    assert FireTimer.new(@args).changes.max_attempts == 61
    assert FireTimer.backoff(%Oban.Job{attempt: 30}) == 60

    early = capture_log(fn -> perform_job(FireTimer, @args, attempt: 60) end)
    refute early =~ @args.timer_id

    last =
      capture_log(fn ->
        assert perform_job(FireTimer, @args, attempt: 61) == {:error, :not_connected}
      end)

    assert last =~ "Dropped timer #{@args.timer_id} of Extension #{@identifier}"
  end
end
