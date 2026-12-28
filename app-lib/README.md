# app-lib

A Helm library chart. It will hold the standard Kubernetes objects of a service as named templates, so that one fix
reaches every project by a new version.

**It holds no templates yet.** A chart that depends on it today gets nothing from it.

A library chart is never installed by itself. A project's chart depends on it, by version:
[Use a chart library](../docs/use-a-library.md). What a new version may change:
[Compatibility](../docs/compatibility.md).
