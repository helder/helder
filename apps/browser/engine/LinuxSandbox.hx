package engine;

#if (hxmc.target == "linux-x86_64" || hxmc.target == "linux-arm64" || (!hxmc.target && helder.os == "linux"))
import helder.engine.text.SystemFonts;
import hxmc.I64;
import hxmc.Platform;
import hxmc.unsafe.Arena;
import hxmc.unsafe.LibC;
import hxmc.unsafe.Linux;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// Landlock for the files, seccomp for the system calls: sockets, programs,
// other processes and the kernel's rarer doors
@:hxmc.unsafe(gc)
class LinuxSandbox {
	static inline var READ = 4 | 8;
	// (write, remove and make files, truncate)
	static inline var WRITE = 2 | 32 | 256 | 16384;
	static inline var DEVICE = 4 | 8 | 2 | 32768;

	static inline var ALLOW = 0x7FFF0000;
	static inline var EPERM = 0x00050001;
	static inline var ENOSYS = 0x00050026;
	static inline var KILL = -2147483648;

	static final READABLE = [
		"/usr", "/lib", "/lib64", "/nix/store", "/run/opengl-driver", "/etc/ld.so.cache", "/etc/fonts", "/etc/localtime", "/etc/glvnd", "/etc/egl", "/etc/drirc",
		"/etc/nvidia", "/proc/self", "/proc/cpuinfo", "/proc/meminfo", "/proc/driver/nvidia", "/proc/modules", "/sys/dev", "/sys/devices", "/sys/class/drm",
		"/sys/bus/pci", "/sys/module/nvidia"
	];

	public static function enter(frameDir:String):String {
		if (call(Platform.arm() ? 167 : 157, 38, 1) != 0) throw "no_new_privs refused";
		var files = landlock(frameDir);
		seccomp();
		return files == "" ? "landlock+seccomp" : 'seccomp alone, files open ($files)';
	}

	static function call(nr:Int, a:I64, b:I64 = 0, c:I64 = 0, d:I64 = 0):Int
		return cast Linux.syscall(nr, a, b, c, d, 0, 0);

	// "", or why there is none
	static function landlock(frameDir:String):String {
		var abi = call(444, 0, 0, 1);
		if (abi < 1) return "no Landlock in this kernel";
		// (it binds the calling thread and those it starts)
		if (sys.FileSystem.readDirectory("/proc/self/task").length > 1) return "threads already running";
		var handled = abi >= 5 ? 0xFFFF : abi >= 3 ? 0x7FFF : abi == 2 ? 0x3FFF : 0x1FFF;
		return Arena.scopedValue(a -> {
			var attr = a.alloc(24);
			Mem.setI64(attr, 0, (handled : I64));
			Mem.setI64(attr, 8, (3 : I64));
			Mem.setI64(attr, 16, (3 : I64));
			var rules = call(444, attr.toI64(), abi >= 6 ? 24 : abi >= 4 ? 16 : 8);
			if (rules < 0) return "no ruleset";
			function open(path:String, access:Int) {
				// (openat, O_PATH | O_CLOEXEC)
				var fd = call(Platform.arm() ? 56 : 257, -100, (a.cstring(path) : Ptr<Void>).toI64(), 0x280000);
				if (fd < 0) return;
				// (a file's rule names no right of a directory)
				var dir = try sys.FileSystem.isDirectory(path) catch (_:Dynamic) false;
				var rule = a.alloc(16);
				var rights = access & handled & (dir ? 0xFFFF : 2 | 4 | 16384 | 32768);
				Mem.setI64(rule, 0, (rights : I64));
				Mem.setI32(rule, 8, fd);
				call(445, rules, 1, rule.toI64());
				call(Platform.arm() ? 57 : 3, fd);
			}
			for (p in READABLE.concat(SystemFonts.directories()))
				open(p, READ);
			for (p in ["/dev/null", "/dev/zero", "/dev/random", "/dev/urandom", "/dev/dri"])
				open(p, DEVICE);
			for (n in sys.FileSystem.readDirectory("/dev"))
				if (StringTools.startsWith(n, "nvidia")) open("/dev/" + n, DEVICE);
			if (frameDir != "") open(frameDir, READ | WRITE);
			var bound = call(446, rules, 0) == 0;
			call(Platform.arm() ? 57 : 3, rules);
			return bound ? "" : "Landlock refused";
		});
	}

	// [x86_64, arm64] (-1: that one has none)
	static final DENIED = [
		// socket, connect, accept, accept4, bind, listen
		[41, 198], [42, 203], [43, 202], [288, 242], [49, 200], [50, 201],
		// execve, execveat, fork, vfork
		[59, 221], [322, 281], [57, -1], [58, -1],
		// ptrace, process_vm_readv, process_vm_writev, kcmp, kill, rt_sigqueueinfo, rt_tgsigqueueinfo
		[101, 117], [310, 270], [311, 271], [312, 272], [62, 129], [129, 138], [297, 240],
		// pidfd_send_signal, pidfd_open, pidfd_getfd, process_madvise, process_mrelease
		[424, 424], [434, 434], [438, 438], [440, 440], [448, 448],
		// unshare, setns, mount, umount2, pivot_root, chroot
		[272, 97], [308, 268], [165, 40], [166, 39], [155, 41], [161, 51],
		// open_tree, move_mount, fsopen, fsconfig, fsmount, fspick, mount_setattr
		[428, 428], [429, 429], [430, 430], [431, 431], [432, 432], [433, 433], [442, 442],
		// bpf, perf_event_open, userfaultfd, add_key, request_key, keyctl, io_uring's
		[321, 280], [298, 241], [323, 282], [248, 217], [249, 218], [250, 219], [425, 425], [426, 426], [427, 427],
		// kexec_load, kexec_file_load, init_module, finit_module, delete_module, reboot
		[246, 104], [320, 294], [175, 105], [313, 273], [176, 106], [169, 142],
		// swapon, swapoff, acct, syslog, personality, quotactl, vhangup, modify_ldt, uselib, iopl, ioperm
		[167, 224], [168, 225], [163, 89], [103, 116], [135, 92], [179, 60], [153, 58], [154, -1], [134, -1], [172, -1], [173, -1],
		// settimeofday, clock_settime, sethostname, setdomainname, name_to_handle_at, open_by_handle_at
		[164, 170], [227, 112], [170, 161], [171, 162], [303, 264], [304, 265],
		// shmget, shmat, shmctl, semget, msgget, mq_open, mq_unlink
		[29, 194], [30, 196], [31, 195], [64, 190], [68, 186], [240, 180], [241, 181],
		// (what Landlock leaves open) truncate, chmod, fchmod, fchmodat, fchmodat2, chown, fchown, lchown, fchownat
		[76, 45], [90, -1], [91, 52], [268, 53], [452, 452], [92, -1], [93, 55], [94, -1], [260, 54],
		// utime, utimes, futimesat, utimensat, setxattr, lsetxattr, fsetxattr, removexattr, lremovexattr, fremovexattr, setxattrat, removexattrat
		[132, -1], [235, -1], [261, -1], [280, 88], [188, 5], [189, 6], [190, 7], [197, 14], [198, 15], [199, 16], [463, 463], [466, 466]
	];

	static function seccomp() {
		var at = Platform.arm() ? 1 : 0, code:Array<Array<Int>> = [];
		inline function op(c:Int, yes:Int, no:Int, k:Int)
			code.push([c, yes, no, k]);
		inline function load(at:Int)
			op(0x20, 0, 0, at);
		inline function ret(k:Int)
			op(0x06, 0, 0, k);
		load(4);
		op(0x15, 1, 0, at == 1 ? 0xC00000B7 : 0xC000003E);
		ret(KILL);
		load(0);
		if (at == 0) {
			// (x32's numbers)
			op(0x35, 0, 1, 0x40000000);
			ret(EPERM);
		}
		for (d in DENIED) {
			if (d[at] < 0) continue;
			op(0x15, 0, 1, d[at]);
			ret(EPERM);
		}
		// clone3: its flags are out of reach, the C library falls back to clone
		op(0x15, 0, 1, 435);
		ret(ENOSYS);
		// clone: threads, in no namespace of their own
		op(0x15, 0, 6, [56, 220][at]);
		load(16);
		op(0x45, 1, 0, 0x10000);
		ret(EPERM);
		op(0x45, 0, 1, 0x7E020080);
		ret(EPERM);
		ret(ALLOW);
		// prlimit64: its own
		op(0x15, 0, 4, [302, 261][at]);
		load(16);
		op(0x15, 1, 0, 0);
		ret(EPERM);
		ret(ALLOW);
		// ioctl: no TIOCSTI, no TIOCLINUX
		op(0x15, 0, 5, [16, 29][at]);
		load(24);
		op(0x15, 1, 0, 0x5412);
		op(0x15, 0, 1, 0x541C);
		ret(EPERM);
		ret(ALLOW);
		ret(ALLOW);
		Arena.scoped(a -> {
			var filter = a.alloc(8 * code.length);
			for (i => c in code) {
				Mem.setI32(filter, 8 * i, c[0] | c[1] << 16 | c[2] << 24);
				Mem.setI32(filter, 8 * i + 4, c[3]);
			}
			var prog = a.alloc(16);
			LibC.memset(prog, 0, 16);
			Mem.setI32(prog, 0, code.length);
			Mem.setPtr(prog, 8, filter);
			// (SECCOMP_FILTER_FLAG_TSYNC: the threads there are, too)
			if (call(Platform.arm() ? 277 : 317, 1, 1, prog.toI64()) != 0) throw 'seccomp refused: ${Linux.errno()}';
		});
	}
}
#end
