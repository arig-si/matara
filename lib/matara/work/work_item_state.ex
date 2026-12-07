defmodule Matara.Work.WorkItemState do
  @moduledoc false

  def values,
    do: [:in_handoff, :pushed_back, :in_work, :paused, :in_review, :accepted, :cancelled]
end
