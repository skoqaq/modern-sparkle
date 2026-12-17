//go:build android && cgo

package main

/*
#include <jni.h>
#include <stdlib.h>

static const char* cm_get_utf(JNIEnv* env, jstring s) {
    if (s == NULL) return NULL;
    return (*env)->GetStringUTFChars(env, s, NULL);
}

static void cm_rel_utf(JNIEnv* env, jstring s, const char* c) {
    if (s != NULL && c != NULL) {
        (*env)->ReleaseStringUTFChars(env, s, c);
    }
}

static jstring cm_new_utf(JNIEnv* env, const char* c) {
    if (c == NULL) return NULL;
    return (*env)->NewStringUTF(env, c);
}
*/
import "C"
import "unsafe"

//export Java_com_clashmodern_clashmodern_ClashVpnService_nativeStart
func Java_com_clashmodern_clashmodern_ClashVpnService_nativeStart(
	env *C.JNIEnv,
	_ C.jobject,
	jHomeDir C.jstring,
	jConfigPath C.jstring,
	jControllerAddr C.jstring,
	jSecret C.jstring,
	jTunFd C.jint,
	jMemLimitMb C.jint,
) C.jstring {
	cHome := C.cm_get_utf(env, jHomeDir)
	cCfg := C.cm_get_utf(env, jConfigPath)
	cCtrl := C.cm_get_utf(env, jControllerAddr)
	cSecret := C.cm_get_utf(env, jSecret)
	defer func() {
		C.cm_rel_utf(env, jHomeDir, cHome)
		C.cm_rel_utf(env, jConfigPath, cCfg)
		C.cm_rel_utf(env, jControllerAddr, cCtrl)
		C.cm_rel_utf(env, jSecret, cSecret)
	}()

	goHome := ""
	if cHome != nil {
		goHome = C.GoString(cHome)
	}
	goCfg := ""
	if cCfg != nil {
		goCfg = C.GoString(cCfg)
	}
	goCtrl := ""
	if cCtrl != nil {
		goCtrl = C.GoString(cCtrl)
	}
	goSecret := ""
	if cSecret != nil {
		goSecret = C.GoString(cSecret)
	}

	if err := StartCore(goHome, goCfg, goCtrl, goSecret, int(jTunFd), int(jMemLimitMb)); err != nil {
		cErr := C.CString(err.Error())
		defer C.free(unsafe.Pointer(cErr))
		return C.cm_new_utf(env, cErr)
	}
	return 0
}

//export Java_com_clashmodern_clashmodern_ClashVpnService_nativeStop
func Java_com_clashmodern_clashmodern_ClashVpnService_nativeStop(env *C.JNIEnv, this C.jobject) {
	StopCore()
}

//export Java_com_clashmodern_clashmodern_ClashVpnService_nativeIsRunning
func Java_com_clashmodern_clashmodern_ClashVpnService_nativeIsRunning(env *C.JNIEnv, this C.jobject) C.jboolean {
	if IsRunning() {
		return C.JNI_TRUE
	}
	return C.JNI_FALSE
}

//export Java_com_clashmodern_clashmodern_ClashVpnService_nativeForceGC
func Java_com_clashmodern_clashmodern_ClashVpnService_nativeForceGC(env *C.JNIEnv, this C.jobject) {
	ForceGC()
}

//export Java_com_clashmodern_clashmodern_ClashVpnService_nativeVersion
func Java_com_clashmodern_clashmodern_ClashVpnService_nativeVersion(env *C.JNIEnv, this C.jobject) C.jstring {
	cVer := C.CString(VersionString())
	defer C.free(unsafe.Pointer(cVer))
	return C.cm_new_utf(env, cVer)
}
