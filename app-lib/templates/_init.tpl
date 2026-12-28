{{- /*
app-lib.init merges the library's defaults under the project's values, in place. Call it with the root context.
Helm puts the defaults under .Values["app-lib"]. A key that the project has keeps its value, false, zero, an empty
text and null included. Two maps are merged key by key; a list is taken as a whole. Calling it again changes nothing.
The key global is merged like any other: Helm has already put the project's global over the library's there.
mergeOverwrite, not merge: merge takes false and an empty text for "not set".
*/ -}}
{{- define "app-lib.init" -}}
{{- $defaults := deepCopy (index .Values "app-lib") -}}
{{- $_ := mergeOverwrite .Values (mergeOverwrite $defaults (deepCopy (omit .Values "app-lib"))) -}}
{{- end -}}
