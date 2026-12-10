defmodule Matara.Extensions.Policy do
  @moduledoc false
  @behaviour Bodyguard.Policy

  import Matara.Access.Scope, only: [is_owner: 1]

  @actions [:list, :register, :get_extension, :delete_extension]

  @impl true
  def authorize(action, scope, _params) when action in @actions and is_owner(scope), do: true
  def authorize(_action, _scope, _params), do: false
end
