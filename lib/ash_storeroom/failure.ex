defmodule AshStoreroom.Failure do
  @moduledoc false
  # Says what went wrong without the values involved. Oban keeps a failed
  # job's error, and both Ash's errors and Elixir's quote the values they
  # refuse, which can be a shopper's.

  alias AshStoreroom.Error

  @doc "Runs `fun`, and turns what it raises, throws or exits with into an error."
  def catch_raise(fun) do
    fun.()
  rescue
    exception -> {:error, {exception, __STACKTRACE__}}
  catch
    kind, reason -> {:error, {left(kind, reason), __STACKTRACE__}}
  end

  # A call to another process that fails quotes the whole call.
  defp left(:exit, {reason, {module, function, args}}) when is_atom(reason) and is_list(args),
    do: "exit: #{reason} in #{Exception.format_mfa(module, function, length(args))}"

  defp left(kind, _reason), do: to_string(kind)

  def describe({failure, stacktrace}) when is_list(stacktrace),
    do: "#{describe(failure)}\n#{stacktrace |> Enum.map(&without_values/1) |> format()}"

  def describe(left) when is_binary(left), do: left

  def describe(%Error{} = error), do: Exception.message(error)

  def describe(%{errors: errors} = error) when is_list(errors),
    do: "#{kind(error)}: #{Enum.map_join(errors, ", ", &kind/1)}"

  def describe(error), do: kind(error)

  defp format(stacktrace), do: Exception.format_stacktrace(stacktrace)

  # The top entry of some errors holds the arguments themselves.
  defp without_values({module, function, args, location}) when is_list(args),
    do: {module, function, length(args), location}

  defp without_values(entry), do: entry

  defp kind(%{__struct__: struct, field: field}) when is_atom(field) and field != nil,
    do: "#{inspect(struct)} on #{field}"

  defp kind(%{__struct__: struct}), do: inspect(struct)
  defp kind(_error), do: "an error that is not an exception"
end
