defmodule Matara.Work.WorkItemState do
  @moduledoc false

  @ended [:accepted, :cancelled]

  def values, do: [:in_handoff, :pushed_back, :in_work, :paused, :in_review] ++ @ended

  def ended, do: @ended

  def ended_strings, do: Enum.map(@ended, &Atom.to_string/1)

  def runner_wanted(state) when state in ["accepted", "cancelled"], do: {"stopped", nil}
  def runner_wanted(state) when state in ["in_handoff", "in_work"], do: {"running", nil}
  def runner_wanted("paused"), do: {"idle", "budget"}
  def runner_wanted(state) when state in ["pushed_back", "in_review"], do: {"idle", "customer"}
end
