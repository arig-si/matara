defmodule MataraWeb.FormProps do
  @moduledoc """
  The part of a form that a Svelte view receives: the named fields' values and errors.

  A form built from a changeset carries the whole struct behind it, so only the fields
  named here leave the server. A field's value is blank unless `echo` names it, so a
  password is not sent back by leaving an option out. Errors appear once the form has an
  action.
  """

  import MataraWeb.ErrorMessages, only: [translate_error: 1]

  alias Phoenix.HTML.Form

  def build(%Form{} = form, fields, opts \\ []) do
    echo = Keyword.get(opts, :echo, [])

    %{
      values: Map.new(fields, &{&1, if(&1 in echo, do: value(form, &1), else: "")}),
      errors: Map.new(fields, &{&1, errors(form, &1)})
    }
  end

  defp value(form, field), do: to_string(Form.input_value(form, field) || "")

  defp errors(form, field), do: for({^field, error} <- form.errors, do: translate_error(error))
end
