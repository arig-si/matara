defmodule ACP2.Capabilities do
  @moduledoc false
  use Ecto.Schema

  import ACP2.LenientEmbed
  import Ecto.Changeset

  alias ACP2.SessionCapabilities

  @primary_key false
  embedded_schema do
    embeds_one :session, SessionCapabilities
  end

  def changeset(capabilities, attrs) do
    capabilities
    |> cast(attrs, [])
    |> cast_valid_embed(:session)
  end
end
