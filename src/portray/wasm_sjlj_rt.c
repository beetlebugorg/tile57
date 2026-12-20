/*
 * The setjmp/longjmp runtime for wasm, vendored from wasi-libc
 * (libc-top-half/musl/src/setjmp/wasm32/rt.c, MIT/Apache-2.0 - see
 * THIRD_PARTY_LICENSES.md).
 *
 * Lua's error path is setjmp/longjmp. On wasm, clang lowers those calls to
 * __wasm_setjmp / __wasm_setjmp_test / __wasm_longjmp plus exception-handling
 * instructions when a file is compiled with:
 *
 *     -mexception-handling -mllvm -wasm-enable-sjlj
 *
 * This file supplies those three helpers and the __c_longjmp exception tag
 * they throw with. It is compiled with the SAME flags as the Lua objects. It must be vendored: the copy inside Zig's
 * bundled wasi-libc only enters libc.a when the exception-handling feature is
 * enabled TARGET-wide, and that build crashes in zig 0.16 (zig compiles it
 * without the sjlj pass, which leaves the tag undefined-weak - rejected by
 * the wasm object writer). Per-file flags on our own objects sidestep the
 * libc build entirely.
 *
 * a runtime implementation for
 * https://github.com/llvm/llvm-project/pull/84137
 * https://docs.google.com/document/d/1ZvTPT36K5jjiedF8MCXbEmYjULJjI723aOAks1IdLLg/edit
 */

#include <stddef.h>
#include <stdint.h>

/*
 * function prototypes
 */
void __wasm_setjmp(void *env, uint32_t label, void *func_invocation_id);
uint32_t __wasm_setjmp_test(void *env, void *func_invocation_id);
void __wasm_longjmp(void *env, int val);

/*
 * jmp_buf should have large enough size and alignment to contain
 * this structure.
 */
struct jmp_buf_impl {
        void *func_invocation_id;
        uint32_t label;

        /*
         * this is a temorary storage used by the communication between
         * __wasm_sjlj_longjmp and WebAssemblyLowerEmscriptenEHSjL-generated
         * logic.
         * ideally, this can be replaced with multivalue.
         */
        struct arg {
                void *env;
                int val;
        } arg;
};

void
__wasm_setjmp(void *env, uint32_t label, void *func_invocation_id)
{
        struct jmp_buf_impl *jb = env;
        if (label == 0) { /* ABI contract */
                __builtin_trap();
        }
        if (func_invocation_id == NULL) { /* sanity check */
                __builtin_trap();
        }
        jb->func_invocation_id = func_invocation_id;
        jb->label = label;
}

uint32_t
__wasm_setjmp_test(void *env, void *func_invocation_id)
{
        struct jmp_buf_impl *jb = env;
        if (jb->label == 0) { /* ABI contract */
                __builtin_trap();
        }
        if (func_invocation_id == NULL) { /* sanity check */
                __builtin_trap();
        }
        if (jb->func_invocation_id == func_invocation_id) {
                return jb->label;
        }
        return 0;
}

/*
 * The exception tag of longjmp. The clang of Zig 0.17 only declares the tag
 * in each object of the sjlj pass, so this file defines it. The tag carries
 * one pointer, an i32 on wasm32.
 */
__asm__(".globl __c_longjmp\n"
        ".tagtype __c_longjmp i32\n"
        "__c_longjmp:\n");

void
__wasm_longjmp(void *env, int val)
{
        struct jmp_buf_impl *jb = env;
        struct arg *arg = &jb->arg;
        /*
         * C standard says:
         * The longjmp function cannot cause the setjmp macro to return
         * the value 0; if val is 0, the setjmp macro returns the value 1.
         */
        if (val == 0) {
                val = 1;
        }
        arg->env = env;
        arg->val = val;
        __builtin_wasm_throw(1, arg); /* 1 == C_LONGJMP */
}
