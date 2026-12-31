@testset "the initial a headword is filed under" begin
	@test initial("ordre") == 'O'
	@test initial("ÉTÉ") == 'E'
	@test initial("ŒIL") == 'O'
	@test initial("œuvre") == 'O'
	@test initial("ÆGAGRE") == 'A'
	@test isnothing(initial(""))
end
