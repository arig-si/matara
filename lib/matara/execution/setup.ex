defmodule Matara.Execution.Setup do
  @moduledoc "The steps of Setup, what happens to a new Workbench before its Harness starts."

  alias JSONRPC.Error
  alias Matara.Execution.Session
  alias Matara.Execution.TreeConfig
  alias Matara.Extensions
  alias Matara.WorkbenchProviders.Command

  @hook "workbench/prepare"
  @hook_timeout_ms to_timeout(hour: 1)
  @script_timeout_ms to_timeout(hour: 1)
  @git_timeout_ms to_timeout(minute: 1)
  @git_script """
  set -eu
  command -v git >/dev/null || exit 0
  git config --global "url.$MATARA_URL/.insteadOf" "$PUBLIC_URL/"
  git config --global "http.$MATARA_URL/.extraHeader" "Authorization: Bearer $MATARA_TOKEN"
  """

  defmodule Step do
    @moduledoc false
    @enforce_keys [:name, :action]
    defstruct [:name, :action, :task]
  end

  def steps(%Session{} = session, workbench_id, %TreeConfig{} = options) do
    with {:ok, extensions} <- Extensions.healthy_connected(options.extensions),
         :ok <- required_are_registered(session, extensions) do
      hooks =
        for %{identifier: identifier, hooks: hooks} <- extensions, @hook in hooks do
          extension_hook(identifier, session, workbench_id)
        end

      {:ok, [git(options.endpoint.url()) | hooks] ++ script(session)}
    end
  end

  defp required_are_registered(session, connected) do
    required = Map.keys(session.extensions)

    case Enum.sort(required -- Enum.map(connected, & &1.identifier)) do
      [] ->
        :ok

      missing ->
        enabled = Extensions.enabled_by_identifier(missing)
        Enum.find_value(missing, :unhealthy, &not_callable(&1, Map.fetch(enabled, &1)))
    end
  end

  defp not_callable(identifier, :error), do: {:error, {:unregistered, identifier}}
  defp not_callable(identifier, {:ok, false}), do: {:error, {:disabled, identifier}}
  defp not_callable(_identifier, {:ok, true}), do: nil

  def prepare(identifier, params, connection_manager) do
    case Extensions.request(identifier, @hook, params, @hook_timeout_ms, connection_manager) do
      {:error, %Error{code: code, message: message}} -> {:error, {:refused, code, message}}
      reply -> reply
    end
  end

  def git(public_url) do
    command = %Command{
      command: ["sh", "-s"],
      stdin: @git_script,
      env: %{"PUBLIC_URL" => public_url},
      timeout_ms: @git_timeout_ms
    }

    %Step{name: "the configuration of git", action: {:exec, command}}
  end

  defp extension_hook(identifier, session, workbench_id) do
    params =
      Map.merge(session.context, %{
        "workbenchId" => workbench_id,
        "harness" => session.harness,
        "configuration" => Map.get(session.extensions, identifier, %{})
      })

    %Step{name: "Extension #{identifier}", action: {:prepare, identifier, params}}
  end

  defp script(%{setup: nil}), do: []

  defp script(%{setup: setup, env: env}) do
    command = %Command{
      command: ["sh", "-s"],
      stdin: setup,
      env: env,
      timeout_ms: @script_timeout_ms
    }

    [%Step{name: "the setup script", action: {:exec, command}}]
  end
end
