defmodule Matara.Runtime.WorkItemRuns do
  @moduledoc false

  alias Matara.Runtime.Events.CrashesCounted
  alias Matara.Runtime.Events.NotResponding
  alias Matara.Runtime.Events.NotRespondingForgotten
  alias Matara.Runtime.Events.RunDecided
  alias Matara.Runtime.Events.RunsBlocked
  alias Matara.Runtime.Events.RunsUnblocked
  alias Matara.Work

  @in_a_row 3
  @forget_after 10
  @max_detail 2_000

  defstruct [
    :work_item_id,
    :blocker,
    :released,
    :unblocked_at,
    :not_responding_run,
    run: 0,
    crashes: 0,
    crash_baseline: 0,
    not_responding_count: 0
  ]

  def report_session(%__MODULE__{} = runs, params),
    do: decide(runs, params, [&block_when_gave_up/2])

  def report_actual(%__MODULE__{} = runs, params) do
    with :ok <- check_image_run(runs, params) do
      decide(runs, params, [
        &block_when_image_incompatible/2,
        &count_crashes/2,
        &block_after_crashes/2
      ])
    end
  end

  def unblock(%__MODULE__{blocker: %{id: id}} = runs, %{blocker_id: id} = params),
    do: decide(runs, params, [&unblocked/2, &new_run_after_image_incompatible/2])

  def unblock(%__MODULE__{}, _params), do: {:ok, []}

  def watch(%__MODULE__{} = runs, params) do
    decide(runs, params, [
      &find_not_responding/2,
      &new_run_when_not_responding/2,
      &block_when_not_responding/2,
      &forget_not_responding/2
    ])
  end

  def apply_event(runs, %RunsBlocked{} = event),
    do: %{runs | blocker: %{id: event.blocker_id, reason: event.reason, run: event.run}}

  def apply_event(runs, %RunsUnblocked{} = event) do
    %{
      runs
      | blocker: nil,
        released: runs.blocker,
        unblocked_at: event.at,
        crash_baseline: runs.crashes,
        not_responding_count: 0
    }
  end

  def apply_event(runs, %CrashesCounted{crashes: crashes}),
    do: %{runs | crashes: crashes, crash_baseline: min(runs.crash_baseline, crashes)}

  def apply_event(runs, %NotResponding{} = event),
    do: %{runs | not_responding_count: event.not_responding_count, not_responding_run: event.run}

  def apply_event(runs, %NotRespondingForgotten{}), do: %{runs | not_responding_count: 0}

  def apply_event(runs, %RunDecided{run: run}), do: %{runs | run: run}

  defp decide(runs, params, rules) do
    {events, _runner} =
      Enum.reduce(rules, {[], runs}, fn rule, {events, runs} ->
        decided = rule.(runs, params)
        {events ++ decided, Enum.reduce(decided, runs, &apply_event(&2, &1))}
      end)

    {:ok, events}
  end

  defp block_when_gave_up(runs, %{status: "gave_up"} = params) do
    if blockable?(runs, params) and after_unblock?(runs, params.since),
      do: [blocked(runs, :gave_up, params.reason || "the runner gave up", params.run)],
      else: []
  end

  defp block_when_gave_up(_runner, _params), do: []

  defp block_when_image_incompatible(runs, %{value: "image_incompatible"} = params) do
    if blockable?(runs, params),
      do: [blocked(runs, :image_incompatible, params.reason, params.run)],
      else: []
  end

  defp block_when_image_incompatible(_runner, _params), do: []

  defp count_crashes(runs, %{crashes: crashes} = params) when crashes != runs.crashes do
    [
      %CrashesCounted{
        work_item_id: runs.work_item_id,
        crashes: crashes,
        reason: params[:reason],
        run: params.run
      }
    ]
  end

  defp count_crashes(_runner, _params), do: []

  defp block_after_crashes(runs, params) do
    in_a_row = runs.crashes - runs.crash_baseline

    if blockable?(runs, params) and in_a_row >= @in_a_row,
      do: [blocked(runs, :crashes, crashes_detail(in_a_row, params[:reason]), params.run)],
      else: []
  end

  defp unblocked(runs, params),
    do: [
      %RunsUnblocked{work_item_id: runs.work_item_id, blocker_id: runs.blocker.id, at: params.at}
    ]

  defp new_run_after_image_incompatible(
         %{released: %{reason: :image_incompatible, run: run}} = runs,
         _params
       )
       when runs.run <= run, do: [run_decided(runs, run + 1, :retried)]

  defp new_run_after_image_incompatible(_runner, _params), do: []

  defp find_not_responding(runs, params) do
    if blockable?(runs, params) and params.wanted_running and params.run >= runs.run and
         quiet_for(params) > params.not_responding_after_ms do
      [
        %NotResponding{
          work_item_id: runs.work_item_id,
          run: params.run,
          heard_at: params.heard_at,
          not_responding_count: runs.not_responding_count + 1,
          at: params.at
        }
      ]
    else
      []
    end
  end

  defp new_run_when_not_responding(%{not_responding_run: run} = runs, _params)
       when is_integer(run) and run >= runs.run, do: [run_decided(runs, run + 1, :not_responding)]

  defp new_run_when_not_responding(_runner, _params), do: []

  defp block_when_not_responding(runs, params) do
    if blockable?(runs, params) and runs.not_responding_count >= @in_a_row,
      do: [
        blocked(
          runs,
          :not_responding,
          not_responding_detail(runs.not_responding_count, params),
          runs.run
        )
      ],
      else: []
  end

  defp forget_not_responding(runs, params) do
    silence = params.not_responding_after_ms

    if runs.not_responding_count > 0 and is_nil(runs.blocker) and params.run >= runs.run and
         DateTime.diff(params.at, params.running_since, :millisecond) >= silence * @forget_after and
         quiet_for(params) <= silence,
       do: [%NotRespondingForgotten{work_item_id: runs.work_item_id, run: params.run}],
       else: []
  end

  defp check_image_run(runs, %{value: "image_incompatible", run: run}) when run < runs.run,
    do: {:error, :conflict}

  defp check_image_run(_runner, _params), do: :ok

  defp blockable?(runs, params), do: is_nil(runs.blocker) and not params.stopped

  defp after_unblock?(%{unblocked_at: nil}, _since), do: true

  defp after_unblock?(%{unblocked_at: unblocked_at}, since),
    do: DateTime.after?(since, unblocked_at)

  defp quiet_for(params), do: DateTime.diff(params.at, last_activity(params), :millisecond)

  defp last_activity(%{heard_at: %DateTime{} = heard, running_since: since}),
    do: if(DateTime.after?(heard, since), do: heard, else: since)

  defp last_activity(%{running_since: since}), do: since

  defp blocked(runs, reason, detail, run) do
    %RunsBlocked{
      work_item_id: runs.work_item_id,
      blocker_id: Work.new_blocker_id(),
      reason: reason,
      detail: detail,
      run: run
    }
  end

  defp run_decided(runs, run, cause),
    do: %RunDecided{work_item_id: runs.work_item_id, run: run, cause: cause}

  defp crashes_detail(count, reason) do
    detail = "crashed #{count} times in a row"

    if reason in [nil, ""],
      do: detail,
      else: String.slice(detail <> ": " <> reason, 0, @max_detail)
  end

  defp not_responding_detail(count, params) do
    seconds = div(params.not_responding_after_ms, 1_000)
    "the runner did not respond #{count} times in a row, each time for #{seconds} s or more"
  end
end
