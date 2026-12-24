defmodule Matara.Extensions.SettingsCards do
  @moduledoc "The cards Extensions show a user on the instance Settings page."

  alias Matara.Extensions.SettingsSource
  alias Matara.Extensions.UiFragment

  require Logger

  @media_type "application/vnd.matara.ui+xml"
  @timeout 10_000

  def list(user, options \\ []) do
    source =
      Keyword.get_lazy(options, :source, fn ->
        Application.get_env(:matara, :extension_settings_source, SettingsSource)
      end)

    source.extensions()
    |> Task.async_stream(&fetched(source, &1, user),
      timeout: Keyword.get(options, :timeout, @timeout),
      on_timeout: :kill_task,
      zip_input_on_exit: true
    )
    |> Enum.flat_map(fn
      {:ok, cards} -> cards
      {:exit, {extension, :timeout}} -> refused(extension, "no answer in time")
    end)
  end

  defp fetched(source, extension, user) do
    card(extension, source.fetch(extension, user))
  catch
    kind, reason -> refused(extension, "fetching it failed with #{failure(kind, reason)}")
  end

  defp failure(:error, %exception{}), do: inspect(exception)
  defp failure(kind, _reason), do: Atom.to_string(kind)

  defp card(_extension, {:ok, %{status: status}}) when status in [403, 404], do: []

  defp card(extension, {:ok, %{status: 200, content_type: content_type, body: body}}) do
    with :ok <- check_media_type(content_type),
         {:ok, tree} <- UiFragment.parse(body, extension.identifier) do
      [shown(extension, {:ok, tree})]
    else
      {:error, reason} -> refused(extension, reason)
    end
  end

  defp card(extension, {:ok, %{status: status}}), do: refused(extension, "status #{status}")
  defp card(extension, {:error, _reason}), do: refused(extension, "it could not be fetched")

  defp check_media_type(content_type) do
    [media_type | _parameters] = String.split(content_type || "", ";")

    if String.downcase(String.trim(media_type)) == @media_type,
      do: :ok,
      else: {:error, :content_type}
  end

  defp refused(extension, reason) do
    Logger.warning(
      "The settings of Extension #{extension.identifier} could not be shown: #{reason}"
    )

    [shown(extension, :error)]
  end

  defp shown(extension, body),
    do: %{
      identifier: extension.identifier,
      title: extension.title || extension.identifier,
      body: body
    }
end
