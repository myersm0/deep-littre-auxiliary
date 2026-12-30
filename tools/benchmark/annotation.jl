const display_width = 88

function print_wrapped(io::IO, indent::AbstractString, text::AbstractString)
	line = indent
	for word in split(text)
		if length(line) + length(word) + 1 > display_width && length(line) > length(indent)
			println(io, line)
			line = indent
		end
		line = line == indent ? line * word : line * " " * word
	end
	length(line) > length(indent) && println(io, line)
	return nothing
end

slice(text::AbstractString, span) =
	SubString(text, span.start_byte, prevind(text, span.end_byte))

# outer marks open first and close last where several fall at one position
function marks(record)
	found = Tuple{NTuple{4, Int}, String}[]
	function enclose!(span, depth, opening, closing)
		push!(found, ((span.start_byte, 1, -span.end_byte, depth), opening))
		push!(found, ((span.end_byte, 0, -span.start_byte, -depth), closing))
		return nothing
	end
	foreach(residual -> enclose!(residual, 0, "«", "»"), record.residuals)
	for assertion in record.assertions
		enclose!(assertion.span, 1, "⟦", "⟧")
		for constituent in assertion.constituents
			enclose!(constituent.span, 2, "[$(constituent.name) ", "]")
		end
	end
	return sort(found; by = first)
end

function annotated(text::AbstractString, record)
	buffer = IOBuffer()
	position = 1
	for ((at, _...), mark) in marks(record)
		print(buffer, SubString(text, position, prevind(text, at)), mark)
		position = at
	end
	position <= ncodeunits(text) && print(buffer, SubString(text, position))
	return String(take!(buffer))
end
