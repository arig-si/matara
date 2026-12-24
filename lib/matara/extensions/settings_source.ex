defmodule Matara.Extensions.SettingsSource do
  @moduledoc "Where the Settings page gets the Extensions that have settings, and what each answers for a user."

  @behaviour __MODULE__

  @type extension :: %{identifier: String.t(), title: String.t() | nil, path: String.t()}
  @type answer :: %{status: pos_integer(), content_type: String.t() | nil, body: binary()}

  @callback extensions() :: [extension()]
  @callback fetch(extension(), user :: struct()) :: {:ok, answer()} | {:error, term()}

  @impl true
  def extensions, do: []

  @impl true
  def fetch(_extension, _user), do: {:error, :unavailable}
end
