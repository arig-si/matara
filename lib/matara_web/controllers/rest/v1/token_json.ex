defmodule MataraWeb.Rest.V1.TokenJSON do
  alias Matara.Access.AccessToken
  alias Matara.Accounts
  alias Matara.Accounts.RuntimePrincipal
  alias Matara.Accounts.UserPrincipal
  alias Matara.Runtime
  alias Matara.Runtime.RunnerPrincipal
  alias Matara.WorkbenchProviders
  alias Matara.WorkbenchProviders.WorkbenchProviderPrincipal

  def create(%{token: %AccessToken{id: id, token: token}}), do: %{data: %{id: id, token: token}}

  def show(%{token: %AccessToken{id: id, principal: principal}}) do
    {:ok, parsed} = parse_principal(principal)
    %{data: Map.put(subject(parsed), :id, id)}
  end

  defp parse_principal(principal) do
    with {:error, _} <- Accounts.parse_user_principal(principal),
         {:error, _} <- Runtime.parse_runner_principal(principal),
         {:error, _} <- WorkbenchProviders.parse_workbench_provider_principal(principal),
         do: Accounts.parse_runtime_principal(principal)
  end

  defp subject(%UserPrincipal{user_id: id}), do: %{kind: :user, subject_id: id}

  defp subject(%RunnerPrincipal{item_id: item_id}),
    do: %{kind: :runner, subject_id: TypeID.uuid(item_id)}

  defp subject(%WorkbenchProviderPrincipal{workbench_provider_id: id}),
    do: %{kind: :workbench_provider, subject_id: id}

  defp subject(%RuntimePrincipal{}), do: %{kind: :runtime, subject_id: nil}
end
