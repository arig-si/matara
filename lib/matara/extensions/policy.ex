defmodule Matara.Extensions.Policy do
  @moduledoc false
  @behaviour Bodyguard.Policy

  import Matara.Access.Scope, only: [is_owner: 1]

  alias Matara.Access.Scope

  @actions [:list, :register, :set_enabled, :delete_extension, :list_storage]

  @impl true
  def authorize(action, scope, _params) when action in @actions and is_owner(scope), do: true
  def authorize(:use_routes, %Scope{kind: :user}, _params), do: true
  def authorize(:use_routes, nil, _params), do: true
  def authorize(_action, _scope, _params), do: false
end
