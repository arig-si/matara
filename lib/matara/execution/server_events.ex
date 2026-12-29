defmodule Matara.Execution.ServerEvents do
  @moduledoc "What an event that is not the answer to a request means for a Workbench in each state."

  @creating [:creating, :listing, :awaiting_ready]
  @exit_states [:attaching, :attached]
  @request_states [:creating, :listing, :starting_harness, :attaching, :stopping, :closing]

  def workbench_changed(:closing, _provider_state), do: :ignore
  def workbench_changed(_state, :failed), do: :close
  def workbench_changed(state, :ready) when state in @creating, do: :ready
  def workbench_changed(_state, _provider_state), do: :ignore

  def harness_exited(state, %{acp_session_id: id}) when state in @exit_states and is_binary(id),
    do: :restart

  def harness_exited(state, _link) when state in @exit_states, do: :close
  def harness_exited(_state, _link), do: :ignore

  def connected(:setting_up, _request), do: :start_over
  def connected(state, nil) when state in @request_states, do: :ask_again
  def connected(state, _request) when state in @request_states, do: :ignore
  def connected(:awaiting_ready, _request), do: {:next, :listing}
  def connected(:attached, _request), do: {:next, :attaching}
  def connected(_state, _request), do: :ignore
end
