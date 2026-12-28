defmodule Matara.Work.WorkerState do
  @moduledoc false

  def values, do: [:waiting, :assigned, :working]
end
