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

  @first "com.example.alarm"
  @second "com.example.other"

  setup do
    url = ScriptedExtension.start!()
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))

    for identifier <- [@first, @second] do
      {:ok, _registered} = Extensions.register(owner, identifier, %{"websocket_url" => url})
    end

    Extensions.subscribe_to_faults()
    start_supervised!({ExtensionsSupervisor, callers: [self()]})
    sockets = Map.new([initialized(), initialized()])
    assert_healthy()
    %{socket: sockets[@first], other: sockets[@second]}
  end

  defp set_enabled(owner, enabled) do
    extension = Extensions.get_extension!(owner, @first)
    {:ok, _} = Extensions.set_enabled(owner, extension, %{"enabled" => enabled})
  end

  defp initialized do
    assert_receive {:from_matara, socket, %{"method" => "initialize"} = request}, 2_000
    ScriptedExtension.answer_initialize(socket, request)
    {request["params"]["extension"]["identifier"], socket}
  end

  defp assert_healthy do
    assert_receive {:extension_faults, faults}, 2_000
    if faults != [], do: assert_healthy()
  end

  defp call(socket, method, params) do
    id = System.unique_integer([:positive])
    message = %{"jsonrpc" => "2.0", "id" => id, "method" => method, "params" => params}
    ScriptedExtension.push(socket, message)
    assert_receive {:from_matara, ^socket, %{"id" => ^id} = answer}, 2_000
    answer
  end

  defp create!(socket, payload \\ %{}) do
    params = %{"at" => "2000-01-01T12:00:00Z", "payload" => payload}
    %{"result" => %{"timerId" => timer_id}} = call(socket, "timer/create", params)
    timer_id
  end

  defp run_due_timers, do: Oban.drain_queue(queue: :default, with_scheduled: true)

  defp fired(socket) do
    assert_receive {:from_matara, ^socket, %{"method" => "timer/fired"} = request}, 2_000
    request
  end

  defp answer(socket, request, answer) do
    message = Map.merge(%{"jsonrpc" => "2.0", "id" => request["id"]}, answer)
    ScriptedExtension.push(socket, message)
  end

  defp state, do: Matara.Repo.one!(Oban.Job).state

  defp assert_state(expected, tries \\ 100) do
    cond do
      state() == expected -> :ok
      tries == 0 -> assert state() == expected
      true -> Process.sleep(10) && assert_state(expected, tries - 1)
    end
  end

  test "sends timer/fired to its creator only, until a result ends it", ctx do
    timer_id = create!(ctx.socket, %{"workbenchId" => "wb_1"})

    run_due_timers()
    request = fired(ctx.socket)

    assert request["params"] == %{
             "timerId" => timer_id,
             "at" => "2000-01-01T12:00:00Z",
             "payload" => %{"workbenchId" => "wb_1"}
           }

    other = ctx.other
    refute_receive {:from_matara, ^other, %{"method" => "timer/fired"}}, 100

    answer(ctx.socket, request, %{"result" => %{}})
    assert_state("cancelled")
  end

  test "sends a timer again that was not answered or got an error", %{socket: socket} do
    timer_id = create!(socket)

    run_due_timers()
    fired(socket)
    assert state() == "scheduled"

    run_due_timers()
    error = %{"error" => %{"code" => -32_603, "message" => "Internal error"}}
    answer(socket, fired(socket), error)

    run_due_timers()
    last = fired(socket)
    assert last["params"]["timerId"] == timer_id

    answer(socket, last, %{"result" => %{}})
    assert_state("cancelled")
  end

  test "cancels a timer over the connection, also while it is being sent again", ctx do
    timer_id = create!(ctx.socket)
    run_due_timers()
    fired(ctx.socket)

    assert %{"error" => %{"code" => -32_013}} =
             call(ctx.other, "timer/cancel", %{"timerId" => timer_id})

    assert %{"result" => %{}} = call(ctx.socket, "timer/cancel", %{"timerId" => timer_id})
    assert state() == "cancelled"
  end

  test "drops and logs a timer not answered in an hour", %{socket: socket} do
    timer_id = create!(socket)
    Matara.Repo.update_all(Oban.Job, set: [meta: %{"snoozed" => 60}])

    run_due_timers()
    fired(socket)
    assert state() == "scheduled"

    log = capture_log(fn -> run_due_timers() end)

    assert log =~ "Dropped timer #{timer_id} of Extension #{@first}"
    assert state() == "completed"
    refute_receive {:from_matara, ^socket, %{"method" => "timer/fired"}}, 100
  end

  defp timer_args(identifier),
    do: %{
      identifier: identifier,
      timer_id: "tmr_01kd5qrfm4f8ksy2ay7x1c9v3h",
      at: "2000-01-01T12:00:00Z",
      payload: ~s({"secret":"not in the log"})
    }

  test "keeps a timer of a disabled Extension without counting its hour", %{socket: socket} do
    create!(socket)
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    Matara.Repo.update_all(Oban.Job, set: [meta: %{"snoozed" => 60}])
    set_enabled(owner, false)

    for _minute <- 1..3, do: run_due_timers()

    assert state() == "scheduled"
    refute_receive {:from_matara, _socket, %{"method" => "timer/fired"}}, 100

    set_enabled(owner, true)
    {@first, socket} = initialized()
    assert_healthy()
    run_due_timers()

    request = fired(socket)
    answer(socket, request, %{"result" => %{}})
    assert_state("cancelled")
  end

  test "keeps a timer whose Extension is not connected for the next minute" do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    attrs = %{"websocket_url" => "ws://127.0.0.1:1/matara"}
    {:ok, _registered} = Extensions.register(owner, "com.example.away", attrs)

    assert perform_job(FireTimer, timer_args("com.example.away")) == {:snooze, 60}
  end

  test "ends a timer whose Extension is not registered and logs no payload", %{socket: socket} do
    log =
      capture_log(fn -> assert perform_job(FireTimer, timer_args("com.example.gone")) == :ok end)

    assert log =~ "A timer fired for Extension com.example.gone, which is not registered"
    refute log =~ "not in the log"
    refute_receive {:from_matara, ^socket, %{"method" => "timer/fired"}}, 100
  end
end
