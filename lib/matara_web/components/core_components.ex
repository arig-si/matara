defmodule MataraWeb.CoreComponents do
  @moduledoc """
  Helpers shared by the web layer. The UI components are the generated Mishka ones in
  `lib/matara_web/components/mishka/`.
  """
  use Gettext, backend: MataraWeb.Gettext

  @doc """
  Translates an error message using gettext.
  """
  def translate_error({msg, opts}) do
    if count = opts[:count] do
      Gettext.dngettext(MataraWeb.Gettext, "errors", msg, msg, count, opts)
    else
      Gettext.dgettext(MataraWeb.Gettext, "errors", msg, opts)
    end
  end
end
