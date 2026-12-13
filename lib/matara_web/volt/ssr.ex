defmodule MataraWeb.Volt.SSR do
  @moduledoc """
  Renders Svelte components on the server in QuickBEAM, a JavaScript runtime inside
  the BEAM. The bundle is loaded again when it is rebuilt.
  """

  @behaviour LiveSvelte.SSR

  use GenServer

  alias LiveSvelte.SSR.NotConfigured
  alias MataraWeb.Volt.Build

  require Logger

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl LiveSvelte.SSR
  def render(name, props, slots) do
    with {:ok, runtime} <- GenServer.call(__MODULE__, :runtime, 30_000),
         {:ok, result} <-
           QuickBEAM.call(runtime, "render", [name, as_in_browser(props), as_in_browser(slots)]) do
      result
    else
      {:error, reason} ->
        Logger.error("Server rendering of #{name} failed: #{inspect(reason)}")
        raise NotConfigured, message: "server rendering failed"
    end
  end

  defp as_in_browser(value), do: value |> LiveSvelte.JSON.encode!() |> JSON.decode!()

  @impl GenServer
  def init(opts) do
    bundle_path = Keyword.get_lazy(opts, :bundle_path, &Build.server_bundle_path/0)
    {:ok, %{runtime: nil, built_at: nil, bundle_path: bundle_path}}
  end

  @impl GenServer
  def handle_call(:runtime, _from, state) do
    case load(state) do
      {:ok, state} -> {:reply, {:ok, state.runtime}, state}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  defp load(%{bundle_path: path} = state) do
    case File.stat(path, time: :posix) do
      {:ok, %{mtime: mtime}} when mtime == state.built_at -> {:ok, state}
      {:ok, %{mtime: mtime}} -> start_runtime(state, mtime)
      {:error, reason} -> {:error, {:no_bundle, path, reason}}
    end
  end

  defp start_runtime(%{bundle_path: path} = state, mtime) do
    if state.runtime, do: QuickBEAM.stop(state.runtime)

    with {:ok, runtime} <- QuickBEAM.start(max_stack_size: 16 * 1024 * 1024),
         {:ok, _} <- QuickBEAM.eval(runtime, File.read!(path)) do
      {:ok, %{state | runtime: runtime, built_at: mtime}}
    end
  end
end
