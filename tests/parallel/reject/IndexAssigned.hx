import helder.scene.parallel.Items;
import helder.scene.parallel.Parallel;

// the index assigned
function main() {
	var a = new Items<Float>(8);
	each(8, i -> {
		i = 0;
		a[i] = 1;
	});
}
