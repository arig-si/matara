defmodule Matara.Execution.WorkbenchTransitions do
  @moduledoc "What an event that is not the answer to a request means for the lifecycle of a Workbench in each state."

  @creating [:creating, :listing, :awaiting_ready]
  @exit_states [:attaching, :attached]
  @request_states [:creating, :listing, :starting_agent, :attaching, :stopping, :closing]

  def workbench_changed(:closing, _provider_state), do: :ignore
  def workbench_changed(_state, :failed), do: :close
  def workbench_changed(state, :ready) when state in @creating, do: :ready
  def workbench_changed(_state, _provider_state), do: :ignore

  def work_item_ended(:closing), do: :ignore
  def work_item_ended(_state), do: :close

  def agent_exited(state) when state in @exit_states, do: :close
  def agent_exited(_state), do: :ignore

  def connected(:setting_up, _request), do: :start_over
  def connected(state, nil) when state in @request_states, do: :ask_again
  def connected(state, _request) when state in @request_states, do: :ignore
  def connected(:awaiting_ready, _request), do: {:next, :listing}
  def connected(:attached, _request), do: {:next, :attaching}
  def connected(_state, _request), do: :ignore
end
