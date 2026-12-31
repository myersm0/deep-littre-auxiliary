const ligature_initials = Dict('Œ' => 'O', 'Æ' => 'A')

function initial(headword::AbstractString)::Union{Char, Nothing}
	isempty(headword) && return nothing
	letter = first(uppercase(Unicode.normalize(headword; stripmark = true)))
	return get(ligature_initials, letter, letter)
end
