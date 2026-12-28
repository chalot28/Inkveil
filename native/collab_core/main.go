package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"encoding/json"
	"unsafe"
)

func marshalCString(v any) *C.char {
	b, err := json.Marshal(v)
	if err != nil {
		return C.CString(`{"ok":false,"error":"json marshal failed"}`)
	}
	return C.CString(string(b))
}

//export collab_verify_and_decrypt_batch
func collab_verify_and_decrypt_batch(reqJSON *C.char) *C.char {
	if reqJSON == nil {
		return marshalCString(BatchResponse{OK: false, Error: "reqJSON is null"})
	}
	var req BatchRequest
	if err := json.Unmarshal([]byte(C.GoString(reqJSON)), &req); err != nil {
		return marshalCString(BatchResponse{OK: false, Error: "invalid request JSON: " + err.Error()})
	}
	resp := VerifyAndDecryptBatch(req)
	return marshalCString(resp)
}

//export collab_compute_presence_slot
func collab_compute_presence_slot(epochKeyB64 *C.char, blockID *C.char) *C.char {
	if epochKeyB64 == nil || blockID == nil {
		return marshalCString(map[string]any{"ok": false, "error": "null argument"})
	}
	slot, err := ComputePresenceSlot(C.GoString(epochKeyB64), C.GoString(blockID))
	if err != nil {
		return marshalCString(map[string]any{"ok": false, "error": err.Error()})
	}
	return marshalCString(map[string]any{"ok": true, "slot": slot})
}

//export collab_free_string
func collab_free_string(ptr *C.char) {
	if ptr != nil {
		C.free(unsafe.Pointer(ptr))
	}
}

func main() {}
