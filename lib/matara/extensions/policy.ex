defmodule Matara.Extensions.Policy do
  @moduledoc false
  @behaviour Bodyguard.Policy

  import Matara.Access.Scope, only: [is_owner: 1]

  @actions [:list, :register, :set_enabled, :delete_extension, :list_storage]

  @impl true
  def authorize(action, scope, _params) when action in @actions and is_owner(scope), do: true
  def authorize(:list_settings_cards, %{kind: :user}, _params), do: true
  def authorize(_action, _scope, _params), do: false
end
