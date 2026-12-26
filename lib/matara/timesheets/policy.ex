defmodule Matara.Timesheets.Policy do
  @moduledoc false
  @behaviour Bodyguard.Policy

  alias Matara.Access.Scope

  @impl true
  def authorize(:read_timesheets, %Scope{kind: kind}, _params), do: kind in [:user, :system]
  def authorize(:write_timesheets, %Scope{kind: :system}, _params), do: true
  def authorize(_action, _scope, _params), do: false
end
