#!/bin/bash

# installation according to https://docs.docker.com/engine/install/ubuntu/


# Check if the script is run as root
if [[ $EUID -ne 0 ]]; then
    echo "This script must be run as root." >&2
    exit 1
fi

# Function to check internet connectivity
check_internet() {
    #wget can Download Data from Webpages, is preinstalled in Ubuntu 24.04 "-q Quiet --spieder no recursion
    wget -q --spider 1.1.1.1 
}
if ! check_internet; then
    echo "ERROR: No internet connection detected. Exiting."
    exit 1
fi

# installation

sudo apt remove $(dpkg --get-selections docker.io docker-compose docker-compose-v2 docker-doc podman-docker containerd runc | cut -f1)
curl -fsSL https://get.docker.com -o get-docker.sh
sudo sh get-docker.sh

# change permissions, so docker doesnt need sudo 
sudo groupadd docker
sudo usermod -aG docker $USER
newgrp docker

# verify if docker runs and permission changed 
docker run hello-world

# remove install script
rm get-docker.sh

# make, plus curl and unzip for downloading Godot in `make build-native`
sudo apt install -y make curl unzip