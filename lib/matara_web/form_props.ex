defmodule MataraWeb.FormProps do
  @moduledoc """
  The part of a form that a Svelte view receives: the named fields' values and errors.

  A form built from a changeset carries the whole struct behind it, so only the fields
  named here leave the server. Errors appear once the form has an action.
  """

  alias MataraWeb.CoreComponents
  alias Phoenix.HTML.Form

  def build(%Form{} = form, fields, opts \\ []) do
    secret = Keyword.get(opts, :secret, [])

    %{
      name: form.name,
      values: Map.new(fields, &{&1, if(&1 in secret, do: "", else: value(form, &1))}),
      errors: Map.new(fields, &{&1, errors(form, &1)})
    }
  end

  defp value(form, field), do: to_string(Form.input_value(form, field) || "")

  defp errors(form, field),
    do: for({^field, error} <- form.errors, do: CoreComponents.translate_error(error))
end
