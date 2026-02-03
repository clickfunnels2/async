# frozen_string_literal: true

# Extension for Ruby's Resolv library to support macOS's /etc/resolver/ custom DNS configuration.
# This enables proper DNS resolution for tools like puma-dev that use domain-specific nameservers.

require 'resolv'

module Resolv
	# A custom resolver that checks macOS's /etc/resolver/ directory for domain-specific DNS configuration.
	# This matches the behavior of macOS's system resolver (mDNSResponder).
	#
	# macOS allows per-domain DNS configuration via files in /etc/resolver/.
	# For example, /etc/resolver/test can specify a custom nameserver for all .test domains.
	class MacOSCustomResolver
		# Initialize the macOS custom resolver.
		# This resolver will check /etc/resolver/ for domain-specific DNS configurations.
		def initialize
			@resolver_cache = {}
			@cache_mutex = Thread::Mutex.new
		end

		# Get all IP addresses for the given name using macOS custom resolvers if available.
		#
		# @parameter name [String] The hostname to resolve
		# @returns [Array<String>] Array of IP addresses, or empty array if no custom resolver
		def getaddresses(name)
			return [] unless custom_resolver = resolver_for(name)

			begin
				custom_resolver.getaddresses(name)
			rescue ResolvError, ResolvTimeout
				[]
			end
		end

		# Get the first IP address for the given name using macOS custom resolvers if available.
		#
		# @parameter name [String] The hostname to resolve
		# @returns [String, nil] IP address or nil if no custom resolver
		def getaddress(name)
			addrs = getaddresses(name)
			addrs.first if addrs.any?
		end

		# Iterate over all IP addresses for the given name using macOS custom resolvers.
		#
		# @parameter name [String] The hostname to resolve
		# @yields [String] Each IP address
		def each_address(name, &block)
			getaddresses(name).each(&block)
		end

		private

		# Get or create a DNS resolver for the given hostname based on /etc/resolver/ configuration.
		#
		# @parameter name [String] The hostname to check
		# @returns [Resolv::DNS, nil] A configured DNS resolver or nil
		def resolver_for(name)
			# Only works on macOS where /etc/resolver/ exists
			return nil unless File.directory?('/etc/resolver')

			# Extract the TLD (e.g., "test" from "app.test")
			parts = name.to_s.split('.')
			return nil if parts.length < 2

			tld = parts.last

			# Check cache first (with thread safety)
			@cache_mutex.synchronize do
				return @resolver_cache[tld] if @resolver_cache.key?(tld)
			end

			# Load and parse the resolver configuration
			resolver = load_resolver_config(tld)

			# Cache the result (even if nil)
			@cache_mutex.synchronize do
				@resolver_cache[tld] = resolver
			end

			resolver
		end

		# Load DNS resolver configuration from /etc/resolver/[tld]
		#
		# @parameter tld [String] The top-level domain to load config for
		# @returns [Resolv::DNS, nil] Configured DNS resolver or nil
		def load_resolver_config(tld)
			resolver_file = "/etc/resolver/#{tld}"
			return nil unless File.exist?(resolver_file)

			nameserver = nil
			port = 53  # Default DNS port
			timeout = nil
			search = nil

			begin
				File.readlines(resolver_file).each do |line|
					line = line.strip
					next if line.empty? || line.start_with?('#')

					case line
					when /^nameserver\s+(\S+)/
						nameserver = $1
					when /^port\s+(\d+)/
						port = $1.to_i
					when /^timeout\s+(\d+)/
						timeout = $1.to_i
					when /^search\s+(.+)/
						search = $1.split(/\s+/)
					end
				end
			rescue => e
				# If we can't read the file, return nil
				return nil
			end

			return nil unless nameserver

			# Create DNS resolver with the custom configuration
			config = { nameserver: [[nameserver, port]] }
			config[:search] = search if search
			resolver = Resolv::DNS.new(config)
			resolver.timeouts = timeout if timeout

			resolver
		rescue => e
			# If anything goes wrong, return nil
			nil
		end
	end

	# Prepend MacOSCustomResolver to the default resolver list on macOS
	# This ensures macOS /etc/resolver/ configurations are checked first
	if File.directory?('/etc/resolver')
		# Get the current default resolvers
		original_resolvers = DefaultResolver.instance_variable_get(:@resolvers)

		# Prepend the macOS custom resolver
		new_resolvers = [MacOSCustomResolver.new] + original_resolvers

		# Update the default resolver
		DefaultResolver.instance_variable_set(:@resolvers, new_resolvers)
	end
end
