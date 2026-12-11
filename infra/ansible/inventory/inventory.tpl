[k8s_master]
{% for ip in k8s_master_ips.split() %}
{{ ip }} ansible_user={{ vm_user }} ansible_ssh_private_key_file={{ ssh_private_key }}
{% endfor %}

[k8s_worker]
{% for ip in k8s_worker_ips.split() %}
{{ ip }} ansible_user={{ vm_user }} ansible_ssh_private_key_file={{ ssh_private_key }}
{% endfor %}

[k8s_storage]
{% for ip in k8s_storage_ips.split() %}
{{ ip }} ansible_user={{ vm_user }} ansible_ssh_private_key_file={{ ssh_private_key }}
{% endfor %}

[k8s_loadbalancer]
{% for ip in k8s_loadbalancer_ips.split() %}
{{ ip }} ansible_user={{ vm_user }} ansible_ssh_private_key_file={{ ssh_private_key }}
{% endfor %}

[k8s_cluster:children]
k8s_master
k8s_worker
