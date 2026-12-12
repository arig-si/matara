defmodule Matara.Runtime.Wanted do
  @moduledoc false

  def of_state(state) when state in ["accepted", "cancelled"], do: {"stopped", nil}
  def of_state(state) when state in ["in_handoff", "in_work"], do: {"running", nil}
  def of_state("paused"), do: {"idle", "budget"}
  def of_state(state) when state in ["pushed_back", "in_review"], do: {"idle", "customer"}
end
