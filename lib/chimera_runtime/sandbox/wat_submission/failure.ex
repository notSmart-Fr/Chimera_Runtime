defmodule ChimeraRuntime.Sandbox.WatSubmission.Failure do
  @moduledoc """
  Pure, total helpers over any `WatSubmission` failure map (submission failure or
  publish saga failure). Messages are built from the stage, field and cause only,
  so they never contain Wasm bytes or source text.
  """

  @max_message 300
  @submission_stages [:validate, :wat_compile, :store]

  @doc "Returns the cause atom of a failure. Never raises."
  @spec cause(term()) :: atom()
  def cause(%{stage: stage, reason: reason}) when stage in @submission_stages do
    if is_atom(reason) and not is_nil(reason), do: reason, else: :unknown
  end

  def cause(%{reason: reason}), do: saga_cause(reason)
  def cause(_other), do: :verification_failed

  @doc "Returns `%{stage, field, cause, message}` with a message of at most 300 characters."
  @spec describe(term()) :: %{
          stage: atom(),
          field: atom() | nil,
          cause: atom(),
          message: String.t()
        }
  def describe(failure) do
    stage = stage(failure)
    field = field(failure)
    cause = cause(failure)

    %{stage: stage, field: field, cause: cause, message: message(stage, field, cause)}
  end

  defp saga_cause({:trap, _}), do: :trap
  defp saga_cause(:timeout), do: :timeout
  defp saga_cause({:fuel_exhausted, _}), do: :timeout
  defp saga_cause({:missing_export, _}), do: :missing_export
  defp saga_cause({:unsatisfied_import, _}), do: :unsatisfied_import
  defp saga_cause({:compile_error, _}), do: :compile_error
  defp saga_cause({:unexpected, _}), do: :unexpected_saga_failure
  defp saga_cause(:publish_in_progress), do: :publish_in_progress
  defp saga_cause(_other), do: :verification_failed

  defp stage(%{stage: stage}) when is_atom(stage) and not is_nil(stage), do: stage
  defp stage(_other), do: :unknown

  defp field(%{field: field}) when is_atom(field), do: field
  defp field(_other), do: nil

  defp message(stage, field, cause) do
    base = "Submission failed at stage #{stage}"
    with_field = if field, do: base <> " (field #{field})", else: base

    (with_field <> ": " <> cause_text(cause) <> ".")
    |> String.slice(0, @max_message)
  end

  defp cause_text(:trap), do: "the module trapped during verification"
  defp cause_text(:timeout), do: "verification exceeded its time limit"
  defp cause_text(:missing_export), do: "the module does not export the requested function"

  defp cause_text(:unsatisfied_import),
    do: "the module requires imports the sandbox does not provide"

  defp cause_text(:compile_error), do: "the module could not be compiled"
  defp cause_text(:unexpected_saga_failure), do: "an unexpected error occurred while publishing"
  defp cause_text(:publish_in_progress), do: "another publish for this plugin is in progress"
  defp cause_text(:verification_failed), do: "verification failed"
  defp cause_text(cause), do: "reason #{cause}"
end
