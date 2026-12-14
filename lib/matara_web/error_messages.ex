defmodule MataraWeb.ErrorMessages do
  @moduledoc """
  The messages the user reads for a changeset or form error.
  """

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
