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
      {:ok, _registered} =
        Extensions.register(owner, identifier, %{"title" => identifier, "websocket_url" => url})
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

  defp run_due_timers do
    Task.async(fn -> Oban.drain_queue(queue: :extension_timers, with_scheduled: true) end)
  end

  defp run_due_timers!, do: Task.await(run_due_timers())

  defp fired(socket) do
    assert_receive {:from_matara, ^socket, %{"method" => "timer/fired"} = request}, 2_000
    request
  end

  defp answer(socket, request, answer) do
    message = Map.merge(%{"jsonrpc" => "2.0", "id" => request["id"]}, answer)
    ScriptedExtension.push(socket, message)
  end

  defp job, do: Matara.Repo.one!(Oban.Job)

  defp timer_args(identifier),
    do: %{
      identifier: identifier,
      timer_id: "tmr_01kd5qrfm4f8ksy2ay7x1c9v3h",
      at: "2000-01-01T12:00:00Z",
      payload: ~s({"secret":"not in the log"})
    }

  test "sends timer/fired to its creator only and ends with its result", ctx do
    timer_id = create!(ctx.socket, %{"workbenchId" => "wb_1"})

    run = run_due_timers()
    request = fired(ctx.socket)

    assert request["params"] == %{
             "timerId" => timer_id,
             "at" => "2000-01-01T12:00:00Z",
             "payload" => %{"workbenchId" => "wb_1"}
           }

    other = ctx.other
    refute_receive {:from_matara, ^other, %{"method" => "timer/fired"}}, 100

    answer(ctx.socket, request, %{"result" => %{}})
    assert %{success: 1} = Task.await(run)
    assert job().state == "completed"
  end

  test "sends a timer again that got an error, and records nothing the Extension said", ctx do
    create!(ctx.socket, %{"secret" => "not in the error"})

    run = run_due_timers()
    error = %{"code" => -32_603, "message" => "not in the error", "data" => "not in the error"}
    answer(ctx.socket, fired(ctx.socket), %{"error" => error})
    Task.await(run)

    assert %{state: "retryable", attempt: 1, errors: [%{"error" => recorded}]} = job()
    assert recorded =~ "answered_with_error"
    refute recorded =~ "not in the error"

    run = run_due_timers()
    answer(ctx.socket, fired(ctx.socket), %{"result" => %{}})
    Task.await(run)
    assert job().state == "completed"
  end

  test "sends a timer again whose connection was lost before the answer", ctx do
    create!(ctx.socket)

    run = run_due_timers()
    fired(ctx.socket)
    ScriptedExtension.disconnect(ctx.socket)
    Task.await(run)

    assert job().state == "retryable"
  end

  test "cancels a timer while Matara waits for its answer", ctx do
    timer_id = create!(ctx.socket)
    run = run_due_timers()
    request = fired(ctx.socket)

    assert %{"error" => %{"code" => -32_013}} =
             call(ctx.other, "timer/cancel", %{"timerId" => timer_id})

    assert %{"result" => %{}} = call(ctx.socket, "timer/cancel", %{"timerId" => timer_id})
    answer(ctx.socket, request, %{"result" => %{}})
    Task.await(run)
    assert job().state == "cancelled"
  end

  test "tries again after 5, 10, 20 and 40 seconds, then each minute, for an hour" do
    max_attempts = FireTimer.new(timer_args(@first)).changes.max_attempts
    waits = Enum.map(1..(max_attempts - 1), &FireTimer.backoff(%Oban.Job{attempt: &1}))

    assert Enum.take(waits, 6) == [5, 10, 20, 40, 60, 60]
    assert Enum.sum(waits) in 3600..3660
    assert FireTimer.timeout(%Oban.Job{}) > to_timeout(second: 10)
  end

  test "a job waiting for an answer finishes within Oban's shutdown grace period" do
    grace =
      :matara
      |> Application.fetch_env!(Oban)
      |> Keyword.get(:shutdown_grace_period, to_timeout(second: 15))

    assert FireTimer.timeout(%Oban.Job{}) < grace
  end

  test "drops a timer after its last attempt and logs it once, without the payload", ctx do
    timer_id = create!(ctx.socket, %{"secret" => "not in the log"})
    Matara.Repo.update_all(Oban.Job, set: [attempt: 62])
    error = %{"error" => %{"code" => -32_603, "message" => "Internal error"}}

    log =
      capture_log(fn ->
        for _attempt <- 63..64 do
          run = run_due_timers()
          answer(ctx.socket, fired(ctx.socket), error)
          Task.await(run)
        end
      end)

    assert [_before, _after] =
             String.split(log, "Dropped timer #{timer_id} of Extension #{@first}")

    refute log =~ "not in the log"
    assert job().state == "discarded"
  end

  test "keeps a timer of a disabled Extension without using up attempts",
       %{socket: disabled} = ctx do
    create!(ctx.socket)
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    set_enabled(owner, false)
    assert_receive {:extension_closed, ^disabled}, 2_000

    for _minute <- 1..3, do: run_due_timers!()

    assert %{state: "scheduled", attempt: 0, max_attempts: 64} = job()

    set_enabled(owner, true)
    assert_receive {:extension_faults, [_unavailable]}, 2_000
    {@first, socket} = initialized()
    assert_healthy()
    run = run_due_timers()
    answer(socket, fired(socket), %{"result" => %{}})
    Task.await(run)
    assert job().state == "completed"
  end

  test "fails at once when the Extension is not connected" do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    attrs = %{"title" => "Timers", "websocket_url" => "ws://127.0.0.1:1/matara"}
    {:ok, _registered} = Extensions.register(owner, "com.example.away", attrs)

    assert perform_job(FireTimer, timer_args("com.example.away")) == {:error, :not_connected}
  end

  test "ends a timer whose Extension is not registered and logs no payload", %{socket: socket} do
    log =
      capture_log(fn -> assert perform_job(FireTimer, timer_args("com.example.gone")) == :ok end)

    assert log =~ "A timer fired for Extension com.example.gone, which is not registered"
    refute log =~ "not in the log"
    refute_receive {:from_matara, ^socket, %{"method" => "timer/fired"}}, 100
  end
end
