defmodule Matara.Work.WorkItemState do
  @moduledoc false

  @ended [:accepted, :cancelled]

  def values, do: [:in_handoff, :pushed_back, :in_work, :paused, :in_review] ++ @ended

  def ended, do: @ended

  def ended_strings, do: Enum.map(@ended, &Atom.to_string/1)

  def ended?(%{state: state}), do: to_string(state) in ended_strings()
end
