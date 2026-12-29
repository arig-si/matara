defmodule Matara.Execution.Policy do
  @moduledoc false
  @behaviour Bodyguard.Policy

  alias Matara.Access.Scope

  @impl true
  def authorize(action, %Scope{kind: :system}, _params)
      when action in [:start_session, :prompt, :read_harnesses], do: true

  def authorize(:read_workbenches, %Scope{kind: :user}, _params), do: true
  def authorize(:read_media_models, %Scope{kind: :worker}, _params), do: true
  def authorize(:generate_media, %Scope{kind: :worker, subject_id: id}, id), do: true
  def authorize(:search_web, %Scope{kind: :worker}, _params), do: true
  def authorize(:fetch_web_page, %Scope{kind: :worker, subject_id: id}, id), do: true
  def authorize(:list_decision_providers, %Scope{kind: :worker}, _params), do: true
  def authorize(:decide, %Scope{kind: :worker, subject_id: id}, id), do: true
  def authorize(:list_extension_tools, %Scope{kind: :worker}, _params), do: true
  def authorize(:call_extension_tool, %Scope{kind: :worker, subject_id: id}, id), do: true
  def authorize(_action, _scope, _params), do: false
end
