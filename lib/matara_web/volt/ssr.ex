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
           QuickBEAM.call(runtime, "render", [
             name,
             LiveSvelte.JSON.prepare(props),
             LiveSvelte.JSON.prepare(slots)
           ]) do
      result
    else
      {:error, {:no_bundle, _path, _reason}} ->
        Logger.warning("#{name} was not rendered on the server: the server bundle is not built")
        raise NotConfigured, message: "server rendering is not built"

      {:error, reason} ->
        Logger.error("Server rendering of #{name} failed: #{inspect(reason)}")
        raise NotConfigured, message: "server rendering failed"
    end
  end

  @impl GenServer
  def init(_opts), do: {:ok, %{runtime: nil, built_at: nil}}

  @impl GenServer
  def handle_call(:runtime, _from, state) do
    case load(state) do
      {:ok, state} -> {:reply, {:ok, state.runtime}, state}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  defp load(state) do
    path = Build.server_bundle_path()

    case File.stat(path, time: :posix) do
      {:ok, %{mtime: mtime}} when mtime == state.built_at -> {:ok, state}
      {:ok, %{mtime: mtime}} -> start_runtime(state, path, mtime)
      {:error, reason} -> {:error, {:no_bundle, path, reason}}
    end
  end

  defp start_runtime(state, path, mtime) do
    if state.runtime, do: QuickBEAM.stop(state.runtime)

    with {:ok, runtime} <- QuickBEAM.start(max_stack_size: 16 * 1024 * 1024),
         {:ok, _} <- QuickBEAM.eval(runtime, File.read!(path)) do
      {:ok, %{runtime: runtime, built_at: mtime}}
    end
  end
end
