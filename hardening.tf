# CIS hardening beyond the Talos defaults.
#
# Talos already ships most of the CIS Kubernetes Benchmark: anonymous auth off,
# Node+RBAC authorization, secrets encrypted at rest, etcd mutual TLS, seccomp
# by default, controller-manager and scheduler bound to 127.0.0.1, profiling
# off. Those need no help here.
#
# What follows is the remainder — the settings Talos leaves at a permissive
# default because tightening them can reject workloads or add log volume, and
# so is left as the cluster operator's call.
#
# See ../harden_k8s_cluster for the kube-bench evaluation these come from.

locals {
  # -------------------------------------------------------------------------
  # Every node
  # -------------------------------------------------------------------------
  hardening_patch = yamlencode({
    machine = {
      kubelet = {
        extraConfig = {
          # CIS 4.2.13. The kernel's process table is a node-wide resource with
          # no per-pod accounting by default, so a single fork-bombing container
          # can render the whole node unschedulable. This caps any one pod well
          # above what a normal workload needs and far below what it takes to
          # exhaust the node.
          podPidsLimit = 4096
        }
      }
    }
  })

  # -------------------------------------------------------------------------
  # Control plane
  # -------------------------------------------------------------------------
  hardening_control_plane_patch = yamlencode({
    cluster = {
      apiServer = {
        # Talos defaults Pod Security Admission to enforce=baseline with
        # audit/warn=restricted — that is, it tells you about restricted
        # violations without acting on them. This promotes restricted to
        # enforcement, which is what CIS 5.2.x is actually asking for: no
        # privileged containers, no host namespaces, no added capabilities, no
        # hostPath, must run non-root, must set seccomp RuntimeDefault.
        #
        # Only `defaults` is set here. Talos already ships a PodSecurity plugin
        # entry exempting kube-system, and config patches are deep-merged rather
        # than substituted — so restating the exemptions appends to the existing
        # list instead of replacing it, producing
        #
        #   exemptions.namespaces: ["kube-system", "kube-system"]
        #
        # which fails PodSecurityConfiguration validation with "Duplicate value"
        # and leaves kube-apiserver in CrashLoopBackOff. Omitting the block
        # inherits Talos' exemption untouched, which is what we want anyway:
        # the control plane, flannel and kube-proxy genuinely cannot satisfy
        # restricted.
        #
        # Namespace labels still override all of this, so a namespace that
        # really does need privileged pods opts out explicitly and visibly:
        #
        #   kubectl label ns <name> pod-security.kubernetes.io/enforce=privileged
        admissionControl = [
          {
            name = "PodSecurity"
            configuration = {
              apiVersion = "pod-security.admission.config.k8s.io/v1"
              kind       = "PodSecurityConfiguration"
              defaults = {
                "enforce"         = "restricted"
                "enforce-version" = "latest"
                "audit"           = "restricted"
                "audit-version"   = "latest"
                "warn"            = "restricted"
                "warn-version"    = "latest"
              }
            }
          }
        ]

        # CIS 3.2.2. Talos' default policy is a single `level: Metadata` rule,
        # which records that a request happened but never what it contained —
        # enough to satisfy "an audit policy exists", not enough to reconstruct
        # what an attacker did.
        #
        # The ordering below matters: audit rules are first-match-wins, so the
        # cheap exclusions come first, then the sensitive resources, then the
        # catch-all. RequestReceived is omitted throughout because it doubles
        # the event count while adding nothing the ResponseComplete event for
        # the same request does not already carry.
        auditPolicy = {
          apiVersion = "audit.k8s.io/v1"
          kind       = "Policy"
          rules = [
            # High-volume, low-signal traffic. These fire constantly and reveal
            # nothing an attacker would care to hide.
            {
              level           = "None"
              nonResourceURLs = ["/healthz*", "/readyz*", "/livez*", "/version", "/metrics"]
            },
            {
              level = "None"
              users = ["system:kube-proxy"]
              verbs = ["watch"]
              resources = [
                { group = "", resources = ["endpoints", "services", "services/status"] }
              ]
            },
            {
              level      = "None"
              userGroups = ["system:nodes"]
              verbs      = ["get", "list", "watch"]
            },

            # Secrets and token exchanges are logged at Metadata deliberately —
            # logging their bodies would copy the very credentials being
            # protected into a log file with a far weaker access model.
            {
              level = "Metadata"
              resources = [
                { group = "", resources = ["secrets", "configmaps"] },
                { group = "authentication.k8s.io", resources = ["tokenreviews"] },
              ]
              omitStages = ["RequestReceived"]
            },

            # Privilege changes. These are the events that matter most after a
            # compromise, so they are captured in full.
            {
              level = "RequestResponse"
              resources = [
                { group = "rbac.authorization.k8s.io", resources = ["clusterroles", "clusterrolebindings", "roles", "rolebindings"] },
                { group = "certificates.k8s.io", resources = ["certificatesigningrequests", "certificatesigningrequests/approval"] },
                { group = "admissionregistration.k8s.io", resources = ["validatingwebhookconfigurations", "mutatingwebhookconfigurations"] },
              ]
              omitStages = ["RequestReceived"]
            },

            # Direct access into a running container, and the node proxy that
            # can be used to reach kubelets directly.
            {
              level = "RequestResponse"
              resources = [
                { group = "", resources = ["pods/exec", "pods/attach", "pods/portforward", "pods/proxy", "nodes/proxy"] }
              ]
              omitStages = ["RequestReceived"]
            },

            # Every other mutation, with the submitted object. Responses are not
            # recorded here — for bulk writes the request is what shows intent,
            # and the response mostly echoes it back at twice the size.
            {
              level      = "Request"
              verbs      = ["create", "update", "patch", "delete", "deletecollection"]
              omitStages = ["RequestReceived"]
            },

            # Catch-all: reads land here, recorded but not expanded.
            {
              level      = "Metadata"
              omitStages = ["RequestReceived"]
            },
          ]
        }
      }
    }
  })
}
