module Fhir
  # The read boundary of a token that is not confined to one patient (system/
  # and user/ scopes): every record of the granted types, and nothing of the
  # others.
  #
  # The up-front scope check only sees the type named in the URL. A request can
  # reach further than that -- $everything, _include / _revinclude, a chained
  # parameter, _has, a conditional reference -- and each of those asks
  # #readable_type? before touching another type. Same interface as
  # Fhir::PatientContext, which additionally narrows WHICH records are visible;
  # a nil context means authentication is off.
  class ScopeContext
    def initialize(scope_set:)
      @scope_set = scope_set
    end

    # nil: no narrowing beyond the caller's own default scope.
    def base_scope_for(_type)
      nil
    end

    def allows_record?(_type, _record)
      true
    end

    def allows_patient?(_patient_id)
      true
    end

    def readable_type?(type)
      @scope_set.allows?(type, :read)
    end
  end
end
