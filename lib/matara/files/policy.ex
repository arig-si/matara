defmodule Matara.Files.Policy do
  @moduledoc false
  @behaviour Bodyguard.Policy

  alias Matara.Access.Scope

  @impl true
  def authorize(_action, %Scope{kind: :system}, _params), do: true
  def authorize(_action, _scope, _params), do: false
end
