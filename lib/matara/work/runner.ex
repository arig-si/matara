defmodule Matara.Work.Runner do
  @moduledoc """
  The Runner of one Work Item: the aggregate that decides when it is held,
  when a retry releases it, and when a new Run starts. Its events are in a
  stream of its own, named after the Work Item, in the `work` partition.

  Each command runs its rules in order. A rule sees the Runner as the events
  of the rules before it left it, and returns the events it decides.

  A Runner is held when its session gave up after the last retry, when it
  crashed three times in a row since the last retry, when it was found not
  responding three times in a row, or when its image is incompatible. A held
  Runner is not held again until a retry releases it. A Runner of an accepted
  or cancelled Work Item is not held.

  `run` is the Run the Runner decided on. A new Run starts when the Run that
  is running is found not responding, and when a retry releases a Runner held
  because the image of its Run is incompatible.
  """

  alias Matara.Work.Events.{
    RunnerCrashesCounted,
    RunnerHeld,
    RunnerNotResponding,
    RunnerRetried,
    RunnerRunDecided,
    RunnerSilencesForgotten
  }

  @final_states ~w(accepted cancelled)
  @retry_states ~w(in_handoff in_work)
  @in_a_row 3
  @forget_after 10
  @max_detail 2_000

  defstruct [
    :work_item_id,
    :hold,
    :released,
    :retried_at,
    :silent_run,
    run: 0,
    crashes: 0,
    crash_baseline: 0,
    silences: 0
  ]

  def report_session(%__MODULE__{} = runner, params),
    do: decide(runner, params, [&hold_when_gave_up/2])

  def report_actual(%__MODULE__{} = runner, params) do
    with :ok <- check_image_run(runner, params) do
      decide(runner, params, [
        &hold_when_image_incompatible/2,
        &count_crashes/2,
        &hold_after_crashes/2
      ])
    end
  end

  def retry(%__MODULE__{} = runner, params) do
    with :ok <- check_held(runner),
         :ok <- check_retry_state(params) do
      decide(runner, params, [&release_hold/2, &new_run_after_image_incompatible/2])
    end
  end

  def amend(%__MODULE__{hold: %{reason: :image_incompatible}} = runner, params),
    do: decide(runner, params, [&release_hold/2, &new_run_after_image_incompatible/2])

  def amend(%__MODULE__{}, _params), do: {:ok, []}

  def watch(%__MODULE__{} = runner, params) do
    decide(runner, params, [
      &find_not_responding/2,
      &new_run_when_not_responding/2,
      &hold_when_not_responding/2,
      &forget_silences/2
    ])
  end

  def apply_event(runner, %RunnerHeld{} = event),
    do: %{runner | hold: Map.take(event, [:reason, :detail, :run])}

  def apply_event(runner, %RunnerRetried{} = event) do
    %{
      runner
      | hold: nil,
        released: runner.hold,
        retried_at: event.at,
        crash_baseline: runner.crashes,
        silences: 0
    }
  end

  def apply_event(runner, %RunnerCrashesCounted{crashes: crashes}),
    do: %{runner | crashes: crashes, crash_baseline: min(runner.crash_baseline, crashes)}

  def apply_event(runner, %RunnerNotResponding{} = event),
    do: %{runner | silences: event.silences, silent_run: event.run}

  def apply_event(runner, %RunnerSilencesForgotten{}), do: %{runner | silences: 0}

  def apply_event(runner, %RunnerRunDecided{run: run}), do: %{runner | run: run}

  defp decide(runner, params, rules) do
    {events, _runner} =
      Enum.reduce(rules, {[], runner}, fn rule, {events, runner} ->
        decided = rule.(runner, params)
        {events ++ decided, Enum.reduce(decided, runner, &apply_event(&2, &1))}
      end)

    {:ok, events}
  end

  defp hold_when_gave_up(runner, %{status: "gave_up"} = params) do
    if holdable?(runner, params) and after_retry?(runner, params.since),
      do: [held(runner, :gave_up, params.reason || "the runner gave up", params.run)],
      else: []
  end

  defp hold_when_gave_up(_runner, _params), do: []

  defp hold_when_image_incompatible(runner, %{value: "image_incompatible"} = params) do
    if holdable?(runner, params),
      do: [held(runner, :image_incompatible, params.reason, params.run)],
      else: []
  end

  defp hold_when_image_incompatible(_runner, _params), do: []

  defp count_crashes(runner, %{crashes: crashes} = params) when crashes != runner.crashes do
    [
      %RunnerCrashesCounted{
        work_item_id: runner.work_item_id,
        crashes: crashes,
        reason: params[:reason],
        run: params.run
      }
    ]
  end

  defp count_crashes(_runner, _params), do: []

  defp hold_after_crashes(runner, params) do
    in_a_row = runner.crashes - runner.crash_baseline

    if holdable?(runner, params) and in_a_row >= @in_a_row,
      do: [held(runner, :crashes, crashes_detail(in_a_row, params[:reason]), params.run)],
      else: []
  end

  defp release_hold(runner, params) do
    [
      %RunnerRetried{
        work_item_id: runner.work_item_id,
        work_order_id: params.work_order_id,
        released: runner.hold.reason,
        retried_by_user_id: params.retried_by_user_id,
        reason_text_id: params.reason_text_id,
        at: params.at
      }
    ]
  end

  defp new_run_after_image_incompatible(
         %{released: %{reason: :image_incompatible, run: run}} = runner,
         _params
       )
       when runner.run <= run,
       do: [run_decided(runner, run + 1, :retried)]

  defp new_run_after_image_incompatible(_runner, _params), do: []

  defp find_not_responding(runner, params) do
    if holdable?(runner, params) and params.wanted_running and params.run >= runner.run and
         silent_for(params) > params.silent_after_ms do
      [
        %RunnerNotResponding{
          work_item_id: runner.work_item_id,
          run: params.run,
          heard_at: params.heard_at,
          silences: runner.silences + 1,
          at: params.at
        }
      ]
    else
      []
    end
  end

  defp new_run_when_not_responding(%{silent_run: run} = runner, _params)
       when is_integer(run) and run >= runner.run,
       do: [run_decided(runner, run + 1, :not_responding)]

  defp new_run_when_not_responding(_runner, _params), do: []

  defp hold_when_not_responding(runner, params) do
    if holdable?(runner, params) and runner.silences >= @in_a_row,
      do: [held(runner, :not_responding, silences_detail(runner.silences, params), runner.run)],
      else: []
  end

  defp forget_silences(runner, params) do
    silence = params.silent_after_ms

    if runner.silences > 0 and is_nil(runner.hold) and params.run >= runner.run and
         DateTime.diff(params.at, params.running_since, :millisecond) >= silence * @forget_after and
         silent_for(params) <= silence,
       do: [%RunnerSilencesForgotten{work_item_id: runner.work_item_id, run: params.run}],
       else: []
  end

  defp check_image_run(runner, %{value: "image_incompatible", run: run}) when run < runner.run,
    do: {:error, :conflict}

  defp check_image_run(_runner, _params), do: :ok

  defp check_held(%{hold: nil}), do: {:error, {:rule, "You can only retry a held Work Item."}}
  defp check_held(_runner), do: :ok

  defp check_retry_state(%{work_item_state: state}) when state in @retry_states, do: :ok

  defp check_retry_state(_params),
    do: {:error, {:rule, "You can only retry a Work Item that is in handoff or in work."}}

  defp holdable?(runner, params),
    do: is_nil(runner.hold) and params.work_item_state not in @final_states

  defp after_retry?(%{retried_at: nil}, _since), do: true
  defp after_retry?(%{retried_at: retried_at}, since), do: DateTime.after?(since, retried_at)

  defp silent_for(params), do: DateTime.diff(params.at, last_activity(params), :millisecond)

  defp last_activity(%{heard_at: %DateTime{} = heard, running_since: since}),
    do: if(DateTime.after?(heard, since), do: heard, else: since)

  defp last_activity(%{running_since: since}), do: since

  defp held(runner, reason, detail, run),
    do: %RunnerHeld{work_item_id: runner.work_item_id, reason: reason, detail: detail, run: run}

  defp run_decided(runner, run, cause),
    do: %RunnerRunDecided{work_item_id: runner.work_item_id, run: run, cause: cause}

  defp crashes_detail(count, reason) do
    detail = "crashed #{count} times in a row"

    if reason in [nil, ""],
      do: detail,
      else: String.slice(detail <> ": " <> reason, 0, @max_detail)
  end

  defp silences_detail(count, params) do
    seconds = div(params.silent_after_ms, 1_000)
    "the runner did not respond #{count} times in a row, each time for #{seconds} s or more"
  end
end
