# frozen_string_literal: true

# List of backports waiting to be accepted in the backports gem
class Set
    # Defined natively since ruby 2.4.0. Only backport when missing: the
    # native version returns self, and libraries (e.g. rexml >= 3.4.5) chain
    # on it, e.g. Set.new.compare_by_identity.replace(array)
    unless method_defined?(:compare_by_identity)
        # Hash#compare_by_identity appeared in ruby 1.9.1
        def compare_by_identity
            @hash.compare_by_identity
            self
        end
    end

    unless method_defined?(:compare_by_identity?)
        # Hash#compare_by_identity? appeard in ruby 1.9.1
        def compare_by_identity?
            @hash.compare_by_identity?
        end
    end
end
