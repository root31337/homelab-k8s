#!/usr/bin/env python3
import re
import sys

def extract_join_command(log_file):
    with open(log_file, "r") as f:
        log_content = f.read()

    # Поиск команды kubeadm join
    join_command = re.search(r"kubeadm join .*", log_content)
    if join_command:
        print(join_command.group(0))
    else:
        print("Команда kubeadm join не найдена!", file=sys.stderr)
        sys.exit(1)

if __name__ == "__main__":
    if len(sys.argv) != 2:
        print("Использование: python3 joinExtractor.py <log_file>", file=sys.stderr)
        sys.exit(1)

    log_file = sys.argv[1]
    extract_join_command(log_file)